import UIKit

/// Copying from a rendered answer restores the source of formulas and flags.
final class AnswerTextView: UITextView {
    /// The line beside a quote. A note has its own colour and a bed under it.
    private static let bar = "quote"
    override func layoutSubviews() {
        super.layoutSubviews()
        if !topEdgeEffect.isHidden { topEdgeEffect.isHidden = true; bottomEdgeEffect.isHidden = true }
        // The layers carry the name instead of a list. UIKit can make this view without running a Swift initialiser, and
        // a stored list would not exist then.
        layer.sublayers?.filter { $0.name == Self.bar }.forEach { $0.removeFromSuperlayer() }
        // A note is a title and the paragraphs after it. They share one bed.
        var notes:[(mark:String,range:NSRange)] = []
        attributedText.enumerateAttribute(.quoteBar,in:NSRange(location:0,length:attributedText.length)) { mark,range,_ in
            guard let mark = mark as? String else { return }
            if let last = notes.last, last.mark == mark { notes[notes.count-1].range = NSUnionRange(last.range,range) } else { notes.append((mark,range)) }
        }
        for (mark,range) in notes {
            let kind = String(mark.prefix { $0 != "#" })
            var box = CGRect.null
            if let manager = textLayoutManager {
                guard let start = manager.textContentManager?.documentRange.location, let from = manager.location(start,offsetBy:range.location), let to = manager.location(from,offsetBy:range.length), let span = NSTextRange(location:from,end:to) else { continue }
                manager.ensureLayout(for:span)
                manager.enumerateTextSegments(in:span,type:.standard,options:.rangeNotRequired) { _,frame,_,_ in box = box.union(frame); return true }
            } else {
                // The lifted copy uses the older text system.
                let glyphs = layoutManager.glyphRange(forCharacterRange:range,actualCharacterRange:nil)
                layoutManager.enumerateLineFragments(forGlyphRange:glyphs) { _,used,_,_,_ in box = box.union(used) }
            }
            guard !box.isNull, box.height > 1 else { continue }
            let tint:UIColor = switch kind {
            case "": TideTheme.tertiary.color
            case "TIP","HINT","SUCCESS": UIColor { $0.userInterfaceStyle == .dark ? #colorLiteral(red:0.4,green:0.77,blue:0.55,alpha:1) : #colorLiteral(red:0.13,green:0.5,blue:0.3,alpha:1) }
            case "WARNING","ATTENTION": UIColor { $0.userInterfaceStyle == .dark ? #colorLiteral(red:0.89,green:0.7,blue:0.35,alpha:1) : #colorLiteral(red:0.66,green:0.44,blue:0,alpha:1) }
            case "CAUTION","DANGER","ERROR","BUG": UIColor { $0.userInterfaceStyle == .dark ? #colorLiteral(red:0.96,green:0.55,blue:0.5,alpha:1) : #colorLiteral(red:0.72,green:0.2,blue:0.17,alpha:1) }
            default: TideTheme.controlAccent.color
            }
            let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft, bar = CALayer()
            bar.frame = CGRect(x:rtl ? bounds.width-3 : 0,y:box.minY,width:3,height:box.height)
            bar.cornerRadius = 1.5
            bar.backgroundColor = tint.resolvedColor(with:traitCollection).cgColor
            if !kind.isEmpty {
                let bed = CALayer()
                bed.name = Self.bar
                bed.frame = CGRect(x:0,y:box.minY-7,width:bounds.width,height:box.height+14)
                bed.cornerRadius = 12
                bed.cornerCurve = .continuous
                bed.backgroundColor = tint.resolvedColor(with:traitCollection).withAlphaComponent(0.1).cgColor
                bed.zPosition = -2
                layer.insertSublayer(bed,at:0)
                bar.frame.origin.x = rtl ? bounds.width-8 : 5
                bar.frame.origin.y += 1; bar.frame.size.height -= 2
            }
            bar.zPosition = -1
            bar.name = Self.bar
            layer.insertSublayer(bar,at:kind.isEmpty ? 0 : 1)
        }
    }
    override func copy(_ sender:Any?) {
        guard selectedRange.length > 0 else { return super.copy(sender) }
        let selected = attributedText.attributedSubstring(from:selectedRange)
        let plain = NSMutableString(string:selected.string)
        var restored = false
        selected.enumerateAttributes(in: NSRange(location:0,length:selected.length),options:.reverse) { attrs,range,_ in
            if let source = (attrs[.formulaSource] ?? attrs[.flagSource]) as? String {
                plain.replaceCharacters(in:range,with:source)
                restored = true
            }
        }
        if restored { UIPasteboard.general.string = plain as String }
        else { super.copy(sender) }
    }
}

/// The same bubble, at the same size and line breaks, with selectable words.
/// It is always shown whole. A message taller than the screen scrolls with the
/// page around it, as one piece.
final class LiftedMessage: UIView {
    let naturalSize: CGSize
    let surface: MessageSurface?
    let text: AnswerTextView
    private let canvas: UIView

    /// Copies what the transcript drew: text, quote and silhouette.
    init(turn:LocalTurn, cell:TurnCell) {
        let original = cell.messageView
        text = cell.bubbleView is UITextView ? AnswerTextView() : Self.labelText()
        naturalSize = original.bounds.size
        if let shape = cell.bubbleView as? MessageSurface {
            let copy = MessageSurface(frame:original.bounds)
            copy.outgoing = shape.outgoing
            copy.pluginBubble = shape.pluginBubble
            copy.joinedAbove = shape.joinedAbove
            copy.joinedBelow = shape.joinedBelow
            surface = copy
            canvas = copy
            super.init(frame:.zero)
            if let quote = turn.replyTo, let place = shape.subviews.first(where:{ $0 is ReplyStrip })?.frame {
                let strip = ReplyStrip(quote,inside:true,jump:{})
                strip.isUserInteractionEnabled = false
                strip.frame = place
                copy.addSubview(strip)
            }
            if let label = shape.subviews.compactMap({ $0 as? UILabel }).first {
                write(label.attributedText ?? NSAttributedString(string:label.text ?? "",attributes:[.font:label.font!]),
                      color:label.textColor,in:label.frame)
                text.accessibilityLabel = label.accessibilityLabel
            }
        } else if let answer = cell.bubbleView as? UITextView {
            surface = nil
            canvas = UIView(frame:original.bounds)
            super.init(frame:.zero)
            write(answer.attributedText,color:nil,in:original.bounds)
            text.accessibilityLabel = answer.accessibilityLabel
        } else {
            // A message of files has no words to select.
            surface = nil
            canvas = original.snapshotView(afterScreenUpdates:false) ?? UIView(frame:original.bounds)
            super.init(frame:.zero)
        }
        addSubview(canvas)
    }

    /// A message with no cell on screen, sized from its own text.
    init(turn:LocalTurn, size:CGSize) {
        text = Self.labelText()
        let copy = MessageSurface(frame:CGRect(origin:.zero,size:size))
        copy.outgoing = turn.role == "user"
        copy.pluginBubble = copy.outgoing && turn.plugin != nil
        naturalSize = size
        surface = copy
        canvas = copy
        super.init(frame:.zero)
        write(NSAttributedString(string:turn.excerpt,attributes:[.font:UIFont.face(forTextStyle:.body)]),
              color:copy.outgoing ? TideTheme.bubbleInk : TideTheme.ink.color,in:copy.bounds.insetBy(dx:15,dy:11))
        addSubview(canvas)
    }
    required init?(coder:NSCoder) { fatalError() }

    /// UILabel leaves out the font's own leading and a text view adds it, which
    /// would push the last lines of a long message out of its bubble.
    private static func labelText() -> AnswerTextView {
        let view = AnswerTextView(usingTextLayoutManager:false)
        view.layoutManager.usesFontLeading = false
        return view
    }

    private func write(_ value:NSAttributedString,color:UIColor?,in frame:CGRect) {
        let copy = NSMutableAttributedString(attributedString:value)
        // UILabel breaks lines with the standard strategy. Match it, or the
        // last word of a line can land elsewhere in the copy.
        copy.enumerateAttribute(.paragraphStyle,in:NSRange(location:0,length:copy.length)) { current,range,_ in
            let style = (current as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            style.lineBreakStrategy = .standard
            if style.lineBreakMode == .byTruncatingTail { style.lineBreakMode = .byWordWrapping }
            copy.addAttribute(.paragraphStyle,value:style,range:range)
        }
        text.backgroundColor = .clear
        text.isEditable = false
        text.isSelectable = true
        text.isScrollEnabled = false
        text.textContainerInset = .zero
        text.textContainer.lineFragmentPadding = 0
        text.clipsToBounds = false
        if let color { text.textColor = color; text.tintColor = color }
        if let color {
            copy.enumerateAttribute(.foregroundColor,in:NSRange(location:0,length:copy.length)) { current,range,_ in
                if current == nil { copy.addAttribute(.foregroundColor,value:color,range:range) }
            }
        }
        text.attributedText = copy
        text.linkTextAttributes = [:]
        text.accessibilityIdentifier = "lifted-message"
        // A hair of slack keeps rounding from wrapping a full line.
        text.frame = CGRect(x:frame.minX,y:frame.minY,width:frame.width+0.5,height:frame.height+2)
        canvas.addSubview(text)
    }

    /// Only the bubble itself takes touches; the margin belongs to the backdrop.
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool {
        bounds.insetBy(dx:-2,dy:-2).contains(point)
    }

    func place(_ origin:CGPoint) {
        let transform = transform
        self.transform = .identity
        frame = CGRect(origin:origin,size:naturalSize)
        self.transform = transform
        canvas.frame = bounds
    }

    func endSelection() {
        text.selectedRange = NSRange(location:0,length:0)
        text.resignFirstResponder()
    }
}
