import SwiftUI
import UIKit

/// A text field in the app, seen the way the keyboard sees one in any other app.
@MainActor final class FieldTarget:TextTarget {
    private weak var view:UITextView?
    init(_ view:UITextView) { self.view = view }
    private func text(_ from:UITextPosition?,_ to:UITextPosition?) -> String {
        guard let view, let from, let to, let range = view.textRange(from:from,to:to) else { return "" }
        return view.text(in:range) ?? ""
    }
    var before:String {
        guard let view, let selection = view.selectedTextRange else { return "" }
        return text(view.beginningOfDocument,view.markedTextRange?.start ?? selection.start)
    }
    var after:String { guard let view else { return "" }; return text(view.selectedTextRange?.end,view.endOfDocument) }
    var selected:String { guard let view, view.markedTextRange == nil, let range = view.selectedTextRange else { return "" }; return view.text(in:range) ?? "" }
    var capitals:UITextAutocapitalizationType { .sentences }
    var corrects:Bool { true }
    var sensitive:Bool { false }
    func insert(_ text:String) { view?.insertText(text) }
    func deleteBackward() { view?.deleteBackward() }
    func mark(_ text:String) { view?.setMarkedText(text,selectedRange:NSRange(location:text.utf16.count,length:0)) }
    func unmark() { view?.unmarkText() }
    func move(_ offset:Int) {
        guard let view, let range = view.selectedTextRange else { return }
        // Characters, as people count them, not UTF-16 units.
        let step = offset < 0 ? -String(before.suffix(-offset)).utf16.count : String(after.prefix(offset)).utf16.count
        guard let place = view.position(from:offset < 0 ? range.start : range.end,offset:step) else { return }
        view.selectedTextRange = view.textRange(from:place,to:place)
    }
    func unselect() { guard let view, let end = view.selectedTextRange?.end else { return }; view.selectedTextRange = view.textRange(from:end,to:end) }
}

/// The same board as the system keyboard, as the input view of a page in the app.
final class BoardInput:UIInputView,KeyboardHost,UIInputViewAudioFeedback {
    private let board:KeyboardBoard
    private let field:FieldTarget
    private weak var text:UITextView?
    private var height:CGFloat = 262
    var enableInputClicksWhenVisible:Bool { true }

    init(_ text:UITextView) {
        self.text = text
        field = FieldTarget(text)
        board = KeyboardBoard(settings:KeyboardShare.settings(),habits:Habits(Habits.location(shared:true)))
        super.init(frame:CGRect(x:0,y:0,width:0,height:262),inputViewStyle:.keyboard)
        allowsSelfSizing = true
        board.host = self
        board.translatesAutoresizingMaskIntoConstraints = false
        addSubview(board)
        NSLayoutConstraint.activate([board.leadingAnchor.constraint(equalTo:leadingAnchor),board.trailingAnchor.constraint(equalTo:trailingAnchor),
            board.topAnchor.constraint(equalTo:topAnchor),board.bottomAnchor.constraint(equalTo:safeAreaLayoutGuide.bottomAnchor,constant:12)])
    }
    required init?(coder:NSCoder) { fatalError() }
    override var intrinsicContentSize:CGSize { CGSize(width:UIView.noIntrinsicMetric,height:height + max(0,safeAreaInsets.bottom - 12)) }
    override func safeAreaInsetsDidChange() { super.safeAreaInsetsDidChange(); invalidateIntrinsicContentSize() }
    override func layoutSubviews() { super.layoutSubviews(); resized() }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { board.update(KeyboardShare.settings()); board.appear() } else { board.disappear() }
    }
    func moved() { board.moved() }

    var target:any TextTarget { field }
    var access:Bool { true }
    var needsGlobe:Bool { false }
    var keyboard:UIKeyboardType { .default }
    var enter:UIReturnKeyType { .default }
    func nextKeyboard(from view:UIView,with event:UIEvent?) {}
    func hideKeyboard() { text?.resignFirstResponder() }
    func spoke(_ language:String) {}
    func resized() {
        guard bounds.width > 0, let screen = window?.screen.bounds.size else { return }
        let pad = traitCollection.userInterfaceIdiom == .pad
        let next = board.measure(bounds.width,landscape:screen.width > screen.height && (pad || traitCollection.verticalSizeClass == .compact),pad:pad)
        guard next != height else { return }
        height = next
        invalidateIntrinsicContentSize()
    }
}

/// Somewhere to try every setting before the keyboard is turned on in iOS.
struct KeyboardLab:UIViewRepresentable {
    @Binding var typing:Bool
    @Binding var text:String

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context:Context) -> UITextView {
        let view = UITextView()
        view.font = .face(forTextStyle:.body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = TideTheme.ink.color
        view.tintColor = TideTheme.controlAccent.color
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top:14,left:11,bottom:14,right:11)
        view.accessibilityIdentifier = "keyboard.lab"
        view.accessibilityLabel = KeyWords.say("Try the keyboard")
        view.delegate = context.coordinator
        view.inlinePredictionType = .no
        view.writingToolsBehavior = .none
        let input = BoardInput(view)
        view.inputView = input
        context.coordinator.input = input
        // The keys on screen are the keyboard here. Suggestions of the system would sit on top of them.
        view.inputAssistantItem.leadingBarButtonGroups = []
        view.inputAssistantItem.trailingBarButtonGroups = []
        return view
    }
    func updateUIView(_ view:UITextView,context:Context) {
        context.coordinator.parent = self
        if view.text != text, view.markedTextRange == nil { view.text = text }
        if typing != view.isFirstResponder {
            let wants = typing
            DispatchQueue.main.async { _ = wants ? view.becomeFirstResponder() : view.resignFirstResponder() }
        }
    }
    @MainActor final class Coordinator:NSObject,UITextViewDelegate {
        var parent:KeyboardLab
        weak var input:BoardInput?
        init(_ parent:KeyboardLab) { self.parent = parent }
        func textViewDidChange(_ view:UITextView) { parent.text = view.text }
        func textViewDidChangeSelection(_ view:UITextView) { if view.markedTextRange == nil { input?.moved() } }
        func textViewDidBeginEditing(_ view:UITextView) { parent.typing = true }
        func textViewDidEndEditing(_ view:UITextView) { parent.typing = false }
    }
}
