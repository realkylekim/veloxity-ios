import SwiftUI
import UIKit

/// One line for code, commands and values. What is typed stays exactly as it was typed: no curly quotes, no long dashes,
/// no corrections. After sending it is ready for the next line, and the arrow keys bring back what was sent before.
struct CodeField:UIViewRepresentable {
    let hint:String
    @Binding var text:String
    var style = UIFont.TextStyle.body
    var send:(()->Void)?

    func makeCoordinator() -> Hand { Hand(self) }
    func makeUIView(context:Context) -> UITextField {
        let field = Line(); field.hand = context.coordinator
        field.autocorrectionType = .no; field.autocapitalizationType = .none; field.spellCheckingType = .no
        field.smartQuotesType = .no; field.smartDashesType = .no; field.smartInsertDeleteType = .no; field.inlinePredictionType = .no
        field.adjustsFontForContentSizeCategory = true; field.textColor = TideTheme.ink.color
        field.font = UIFontMetrics(forTextStyle:style).scaledFont(for:.monospacedSystemFont(ofSize:style == .body ? 16 : 13,weight:.regular))
        field.delegate = context.coordinator
        field.addTarget(context.coordinator,action:#selector(Hand.typed(_:)),for:.editingChanged)
        field.setContentHuggingPriority(.defaultLow,for:.horizontal); field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        field.setContentHuggingPriority(.required,for:.vertical)
        return field
    }
    func updateUIView(_ field:UITextField,context:Context) {
        context.coordinator.of = self
        // Text that a keyboard is still composing is left alone.
        if field.text != text, field.markedTextRange == nil { field.text = text }
        field.placeholder = hint; field.accessibilityLabel = hint; field.returnKeyType = send == nil ? .done : .go
    }

    final class Hand:NSObject,UITextFieldDelegate {
        var of:CodeField
        private var sent:[String] = [], at = 0
        init(_ of:CodeField) { self.of = of }
        @objc func typed(_ field:UITextField) { of.text = field.text ?? "" }
        func textFieldShouldReturn(_ field:UITextField) -> Bool {
            guard let send = of.send else { field.resignFirstResponder(); return false }
            let line = field.text ?? ""
            guard !line.trimmingCharacters(in:.whitespaces).isEmpty else { return false }
            if sent.last != line { sent.append(line) }
            at = sent.count; of.text = line; send()
            // Emptied at once. Later it would take away what has been typed since.
            field.text = ""; of.text = ""; return false
        }
        fileprivate func recall(_ step:Int,_ field:UITextField) {
            guard !sent.isEmpty else { return }
            at = min(sent.count,max(0,at + step)); let line = at < sent.count ? sent[at] : ""
            field.text = line; of.text = line
        }
    }
    private final class Line:UITextField {
        weak var hand:Hand?
        override var keyCommands:[UIKeyCommand]? {
            guard hand?.of.send != nil else { return nil }
            return [UIKeyCommand(input:UIKeyCommand.inputUpArrow,modifierFlags:[],action:#selector(older)),UIKeyCommand(input:UIKeyCommand.inputDownArrow,modifierFlags:[],action:#selector(newer))].map { $0.wantsPriorityOverSystemBehavior = true; return $0 }
        }
        @objc private func older() { hand?.recall(-1,self) }
        @objc private func newer() { hand?.recall(1,self) }
    }
}
