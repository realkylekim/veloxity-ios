import SwiftUI
import UIKit

/// Keeps a field of this device and a field of a program the same. Whoever writes last is right, and letters that are still
/// being put together, as in Chinese or Japanese, are sent when they are finished.
@MainActor final class NativeTyping {
    let state:NativeState, id:String
    private(set) var shown = ""
    private var marked = 0..<0
    init(_ state:NativeState,_ id:String) { self.state = state; self.id = id }
    var guest:GuestText? { state.program.texts[id] }

    /// What was changed here, as the shortest piece that differs.
    func typed(_ text:String) {
        let old = Array(shown.unicodeScalars), new = Array(text.unicodeScalars)
        var head = 0, tail = 0
        while head < min(old.count,new.count), old[head] == new[head] { head += 1 }
        while tail < min(old.count,new.count) - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        guard head < old.count - tail || head < new.count - tail else { return }
        shown = text
        state.program.edit(id,from:head,to:old.count - tail,put:String(String.UnicodeScalarView(new[head..<(new.count - tail)])))
    }
    func marked(_ range:NSRange,in text:String) {
        guard text == shown, let here = GuestText.scalars(range,in:text), here != marked, guest?.selection != here else { return }
        marked = here; state.program.select(id,here)
    }
    /// What the program has now, when it is something else than what stands here.
    func news() -> (text:String,range:NSRange?)? {
        guard let guest, guest.text != shown else { return nil }
        shown = guest.text; marked = guest.selection
        return (guest.text,GuestText.utf16(guest.selection,in:guest.text))
    }
}

/// The large field of an editor: the text of the program in a text view of the system, with everything that one can do.
struct NativeWriter:View {
    let state:NativeState, id:String
    @ObservedObject private var box:NativeBox
    @ObservedObject private var lines:NativeBox
    init(state:NativeState,id:String) { self.state = state; self.id = id; box = state.box(id); lines = state.box(state.numbered ?? "") }
    var body:some View { Field(state:state,id:id,numbers:state.numbered.map { state.program.value($0).isOn } ?? false,edit:state[id]?.edit != false && state[id]?.off != true,text:state.program.texts[id]?.text ?? "") }

    private struct Field:UIViewRepresentable {
        let state:NativeState, id:String, numbers:Bool, edit:Bool, text:String
        func makeCoordinator() -> Pen { Pen(NativeTyping(state,id)) }
        func makeUIView(context:Context) -> UITextView {
            let view = NumberedText(usingTextLayoutManager:true); view.delegate = context.coordinator; view.backgroundColor = .clear; view.textColor = TideTheme.ink.color
            view.adjustsFontForContentSizeCategory = true; view.font = state.role == .editor ? .code(ofSize:UIFontMetrics(forTextStyle:.body).scaledValue(for:15)) : .face(forTextStyle:.body)
            view.unveiled(); view.isFindInteractionEnabled = true; view.keyboardDismissMode = .interactive; view.alwaysBounceVertical = true
            view.accessibilityIdentifier = "native.text"; view.inputAccessoryView = KeyDown(view)
            // Code is not prose. Nothing in it is put right by itself.
            if state.role == .editor { view.autocorrectionType = .no; view.autocapitalizationType = .none; view.smartQuotesType = .no; view.smartDashesType = .no; view.smartInsertDeleteType = .no }
            return view
        }
        func updateUIView(_ view:UITextView,context:Context) {
            if view.isEditable != edit { view.isEditable = edit }
            (view as? NumberedText)?.numbers = numbers
            guard view.markedTextRange == nil, let next = context.coordinator.typing.news() else { return }
            let at = view.contentOffset, held = view.isFirstResponder
            context.coordinator.quiet = true; view.text = next.text; (view as? NumberedText)?.counted = nil
            if held, let range = next.range { view.selectedRange = range }
            view.layoutIfNeeded(); view.setContentOffset(at,animated:false); context.coordinator.quiet = false
        }
        final class Pen:NSObject,UITextViewDelegate {
            let typing:NativeTyping; var quiet = false
            init(_ typing:NativeTyping) { self.typing = typing }
            func textViewDidBeginEditing(_ view:UITextView) { typing.state.program.focus(typing.id) }
            func textViewDidChange(_ view:UITextView) { (view as? NumberedText)?.counted = nil; if !quiet, view.markedTextRange == nil { typing.typed(view.text) } }
            func textViewDidChangeSelection(_ view:UITextView) { if !quiet, view.markedTextRange == nil, view.isFirstResponder { typing.marked(view.selectedRange,in:view.text) } }
            func textViewDidEndEditing(_ view:UITextView) { typing.typed(view.text) }
        }
    }
}

/// A text with the numbers of its lines beside it. Only those in sight are drawn, and a long line has its number once.
final class NumberedText:UITextView {
    var numbers = false { didSet { guard numbers != oldValue else { return }; edge.isHidden = !numbers; counted = nil } }
    /// Where the lines begin. Asked for again once the text is another.
    var counted:[Int]? { didSet { if numbers, counted == nil { setNeedsLayout(); edge.setNeedsDisplay() } } }
    private lazy var edge:Edge = { let one = Edge(); one.text = self; one.isHidden = true; one.isOpaque = false; one.backgroundColor = .clear; one.isUserInteractionEnabled = false; one.contentMode = .redraw; one.isAccessibilityElement = false; addSubview(one); return one }()
    private var starts:[Int] {
        if let counted { return counted }
        var all = [0]; let text = (text ?? "") as NSString; var at = 0
        while at < text.length { let next = text.range(of:"\n",range:NSRange(location:at,length:text.length - at)); guard next.location != NSNotFound else { break }; at = NSMaxRange(next); all.append(at) }
        counted = all; return all
    }
    private var small:UIFont { .code(ofSize:max(10,(font?.pointSize ?? 15) - 3)) }
    override func layoutSubviews() {
        let right = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let wide = numbers ? ceil(("\(max(99,starts.count))" as NSString).size(withAttributes:[.font:small]).width) + 20 : 0, inset = UIEdgeInsets(top:14,left:right ? 12 : max(12,wide),bottom:28,right:right ? max(12,wide) : 12)
        if textContainerInset != inset { textContainerInset = inset }
        super.layoutSubviews()
        guard numbers else { return }
        let next = CGRect(x:right ? bounds.maxX - wide : bounds.minX,y:bounds.minY,width:wide,height:bounds.height)
        if edge.frame != next { edge.frame = next; edge.setNeedsDisplay() }
    }
    private final class Edge:UIView {
        weak var text:NumberedText?
        override func draw(_ rect:CGRect) {
            guard let text, let layout = text.textLayoutManager, let content = layout.textContentManager else { return }
            let starts = text.starts, shift = text.textContainerInset.top - text.contentOffset.y, look:[NSAttributedString.Key:Any] = [.font:text.small,.foregroundColor:TideTheme.secondary.color], right = text.effectiveUserInterfaceLayoutDirection == .rightToLeft
            func put(_ number:Int,_ y:CGFloat,_ high:CGFloat) { let word = "\(number)" as NSString, size = word.size(withAttributes:look); word.draw(at:CGPoint(x:right ? 12 : bounds.width - size.width - 8,y:y + (high - size.height) / 2),withAttributes:look) }
            let first = layout.textLayoutFragment(for:CGPoint(x:0,y:max(0,-shift)))?.rangeInElement.location ?? layout.documentRange.location, line = text.font?.lineHeight ?? 18
            var drawn = 0
            layout.enumerateTextLayoutFragments(from:first,options:[.ensuresLayout,.ensuresExtraLineFragment]) { one in
                let box = one.layoutFragmentFrame, at = content.offset(from:layout.documentRange.location,to:one.rangeInElement.location)
                // The number of lines that begin at or before this place.
                var low = 0, high = starts.count
                while low < high { let mid = (low + high) / 2; if starts[mid] <= at { low = mid + 1 } else { high = mid } }
                put(low,box.minY + shift,one.textLineFragments.first?.typographicBounds.height ?? line); drawn = low
                // The empty line at the very end belongs to the fragment before it.
                if low == starts.count - 1, starts.last == (text.text as NSString).length, one.textLineFragments.count > 1, let end = one.textLineFragments.last, end.characterRange.length == 0 { put(low + 1,box.minY + shift + end.typographicBounds.minY,end.typographicBounds.height); drawn = low + 1 }
                return box.maxY + shift < bounds.height
            }
            if drawn == 0 { put(1,shift,line) }
        }
    }
}

/// A field of one line.
struct NativeEntry:View {
    let state:NativeState, id:String
    @ObservedObject private var box:NativeBox
    init(state:NativeState,id:String) { self.state = state; self.id = id; box = state.box(id) }
    var body:some View {
        if let node = state[id] {
            Field(state:state,id:id,node:node,text:state.program.texts[id]?.text ?? "").frame(minHeight:44)
        }
    }
    private struct Field:UIViewRepresentable {
        let state:NativeState, id:String, node:PartNode, text:String
        func makeCoordinator() -> Pen { Pen(NativeTyping(state,id)) }
        func makeUIView(context:Context) -> UITextField {
            let view = UITextField(); view.delegate = context.coordinator; view.textColor = TideTheme.ink.color; view.font = .face(forTextStyle:.body); view.adjustsFontForContentSizeCategory = true
            view.clearButtonMode = .whileEditing; view.returnKeyType = node.kind == .search ? .search : .done; view.accessibilityIdentifier = "native.entry"
            view.autocorrectionType = .no; view.autocapitalizationType = .none
            view.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            view.addTarget(context.coordinator,action:#selector(Pen.changed(_:)),for:.editingChanged); return view
        }
        func updateUIView(_ view:UITextField,context:Context) {
            view.isEnabled = !node.off && node.edit; view.isSecureTextEntry = node.secret
            view.attributedPlaceholder = NSAttributedString(string:node.hint,attributes:[.foregroundColor:TideTheme.secondary.color]); if view.accessibilityLabel == nil, !node.tip.isEmpty { view.accessibilityLabel = node.tip }
            guard !node.secret, view.markedTextRange == nil, let next = context.coordinator.typing.news() else { return }
            view.text = next.text
            if view.isFirstResponder, let range = next.range, let from = view.position(from:view.beginningOfDocument,offset:range.location), let to = view.position(from:from,offset:range.length) { view.selectedTextRange = view.textRange(from:from,to:to) }
        }
        func sizeThatFits(_ proposal:ProposedViewSize,uiView:UITextField,context:Context) -> CGSize? { CGSize(width:proposal.width ?? 200,height:max(44,uiView.intrinsicContentSize.height)) }
        final class Pen:NSObject,UITextFieldDelegate {
            let typing:NativeTyping
            init(_ typing:NativeTyping) { self.typing = typing }
            func textFieldDidBeginEditing(_ view:UITextField) { typing.state.program.focus(typing.id) }
            @objc func changed(_ view:UITextField) {
                guard view.markedTextRange == nil else { return }
                // What is secret is never read back, so it goes over as a whole.
                if view.isSecureTextEntry { typing.state.program.set(typing.id,.text(view.text ?? "")) } else { typing.typed(view.text ?? "") }
            }
            func textFieldShouldReturn(_ view:UITextField) -> Bool { typing.state.program.press(typing.id); view.resignFirstResponder(); return true }
        }
    }
}
