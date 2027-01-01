import UIKit

/// What a keyboard needs so that words can be put together before they are written, as in Chinese, Japanese and Korean. The
/// text here is only ever the word in the making; what is finished goes to the computer and is gone from here.
final class HandsPlace:UITextPosition { let at:Int; init(_ at:Int) { self.at = at } }
final class HandsRange:UITextRange {
    let low:Int, high:Int
    init(_ low:Int,_ high:Int) { self.low = min(low,high); self.high = max(low,high) }
    override var start:UITextPosition { HandsPlace(low) }
    override var end:UITextPosition { HandsPlace(high) }
    override var isEmpty:Bool { low == high }
}
extension ScreenHands:UITextInput {
    private func at(_ place:UITextPosition?) -> Int { min(length,max(0,(place as? HandsPlace)?.at ?? length)) }
    private var length:Int { (marked as NSString).length }

    func setMarkedText(_ text:String?,selectedRange:NSRange) {
        // With ctrl held a letter is a command, not the beginning of a word.
        if marked.isEmpty, commanding, let text, text.count == 1, let letter = text.lowercased().first, letter.isASCII, letter.isLetter || letter.isNumber {
            commanded = (letter,CACurrentMediaTime()); send(String(letter)); forget(); return
        }
        // The keyboard may say the letter of a command once more, although it has been told to forget it.
        if marked.isEmpty, let last = commanded, let text, text.lowercased() == String(last.letter), CACurrentMediaTime() - last.at < 0.3 { commanded = nil; DispatchQueue.main.async { [weak self] in self?.forget() }; return }
        marked = text ?? ""; cursor = min(length,selectedRange.location == NSNotFound ? length : selectedRange.location + selectedRange.length)
        composing?(marked,at)
    }
    private func forget() { inputDelegate?.textWillChange(self); inputDelegate?.textDidChange(self) }
    func unmarkText() { let text = marked; clear(); for letter in text { send(String(letter)) } }
    func clear() { guard !marked.isEmpty else { return }; marked = ""; cursor = 0; composing?("",at) }
    var markedTextRange:UITextRange? { marked.isEmpty ? nil : HandsRange(0,length) }
    var markedTextStyle:[NSAttributedString.Key:Any]? { get { nil } set {} }
    var selectedTextRange:UITextRange? { get { HandsRange(cursor,cursor) } set { if let range = newValue as? HandsRange { cursor = min(length,range.high) } } }

    func text(in range:UITextRange) -> String? { guard let range = range as? HandsRange else { return nil }; let low = min(length,range.low); return (marked as NSString).substring(with:NSRange(location:low,length:min(length,range.high) - low)) }
    func replace(_ range:UITextRange,withText text:String) { clear(); insertText(text) }
    var beginningOfDocument:UITextPosition { HandsPlace(0) }
    var endOfDocument:UITextPosition { HandsPlace(length) }
    func textRange(from:UITextPosition,to:UITextPosition) -> UITextRange? { HandsRange(at(from),at(to)) }
    func position(from:UITextPosition,offset:Int) -> UITextPosition? { let next = at(from) + offset; return (0...length).contains(next) ? HandsPlace(next) : nil }
    func position(from:UITextPosition,in direction:UITextLayoutDirection,offset:Int) -> UITextPosition? { position(from:from,offset:direction == .left || direction == .up ? -offset : offset) }
    func compare(_ one:UITextPosition,to other:UITextPosition) -> ComparisonResult { let a = at(one), b = at(other); return a < b ? .orderedAscending : a > b ? .orderedDescending : .orderedSame }
    func offset(from:UITextPosition,to:UITextPosition) -> Int { at(to) - at(from) }
    func position(within range:UITextRange,farthestIn direction:UITextLayoutDirection) -> UITextPosition? { direction == .left || direction == .up ? range.start : range.end }
    func characterRange(byExtending position:UITextPosition,in direction:UITextLayoutDirection) -> UITextRange? { let one = at(position); return direction == .left || direction == .up ? HandsRange(0,one) : HandsRange(one,length) }
    func baseWritingDirection(for position:UITextPosition,in direction:UITextStorageDirection) -> NSWritingDirection { .natural }
    func setBaseWritingDirection(_ direction:NSWritingDirection,for range:UITextRange) {}
    /// The list of words of a real keyboard opens here.
    func firstRect(for range:UITextRange) -> CGRect { caret }
    func caretRect(for position:UITextPosition) -> CGRect { caret }
    func selectionRects(for range:UITextRange) -> [UITextSelectionRect] { [] }
    func closestPosition(to point:CGPoint) -> UITextPosition? { HandsPlace(length) }
    func closestPosition(to point:CGPoint,within range:UITextRange) -> UITextPosition? { range.end }
    func characterRange(at point:CGPoint) -> UITextRange? { nil }
}

/// The word in the making, right above the keyboard. The program only gets it once it is finished.
final class HandsWords:UIView {
    private let label = UILabel()
    init() {
        super.init(frame:.zero)
        isUserInteractionEnabled = false; isHidden = true
        overrideUserInterfaceStyle = .dark
        backgroundColor = TideTheme.floating.color; layer.cornerRadius = 12; layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor; layer.shadowOpacity = 0.3; layer.shadowRadius = 10; layer.shadowOffset = CGSize(width:0,height:4)
        label.font = .face(forTextStyle:.body); label.adjustsFontForContentSizeCategory = true; label.maximumContentSizeCategory = .accessibilityMedium; label.textColor = TideTheme.ink.color; label.lineBreakMode = .byTruncatingHead; label.textAlignment = .center
        addSubview(label)
    }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ text:String,above area:CGRect) {
        isHidden = text.isEmpty
        guard !text.isEmpty else { return }
        label.attributedText = NSAttributedString(string:text,attributes:[.font:label.font as Any,.foregroundColor:TideTheme.ink.color,.underlineStyle:NSUnderlineStyle.single.rawValue,.underlineColor:TideTheme.controlAccent.color])
        let size = label.intrinsicContentSize, wide = min(area.width - 32,size.width + 32), high = size.height + 18
        bounds.size = CGSize(width:wide,height:high); center = CGPoint(x:area.midX,y:area.maxY - high / 2 - 8)
        label.frame = bounds.insetBy(dx:12,dy:4)
    }
}
