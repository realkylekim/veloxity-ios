import UIKit

/// The system keyboard extension. It holds the board and speaks to the document. The network is used
/// for one thing, searching GIPHY, and only once someone has turned that on.
final class KeyboardViewController:UIInputViewController,KeyboardHost {
    private final class ClickView:UIInputView,UIInputViewAudioFeedback { var enableInputClicksWhenVisible:Bool { true } }

    private var board:KeyboardBoard?
    private var height:NSLayoutConstraint?
    private lazy var document = DocumentTarget(self)
    private var habits:Habits?
    private let store = UserDefaults.standard

    override func loadView() {
        let view = ClickView(frame:.zero,inputViewStyle:.keyboard)
        view.allowsSelfSizing = true
        inputView = view
    }
    /// Settings come from the app. Without them the defaults, and what this keyboard saw last, are enough to type.
    private func settings() -> KeyboardSettings {
        var found = KeyboardShare.settings()
        if let hand = store.string(forKey:"keyboard.hand").flatMap(KeyboardSettings.Hand.init) { found.hand = hand }
        return found
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        let settings = settings()
        let habits = Habits(Habits.location(shared:hasFullAccess))
        if habits.snapshot.cleared != settings.cleared { habits.clear(settings.cleared) }
        self.habits = habits
        let board = KeyboardBoard(settings:settings,habits:habits)
        self.board = board
        board.host = self
        board.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(board)
        let height = view.heightAnchor.constraint(equalToConstant:262)
        // The system adds its own height for a moment while it rotates.
        height.priority = UILayoutPriority(999)
        self.height = height
        NSLayoutConstraint.activate([board.leadingAnchor.constraint(equalTo:view.leadingAnchor),board.trailingAnchor.constraint(equalTo:view.trailingAnchor),
            board.topAnchor.constraint(equalTo:view.topAnchor),board.bottomAnchor.constraint(equalTo:view.bottomAnchor),height])
        requestSupplementaryLexicon { [weak board] lexicon in
            let words = Dictionary(lexicon.entries.map { ($0.userInput.lowercased(),$0.documentText) },uniquingKeysWith:{ a,_ in a })
            DispatchQueue.main.async { board?.session.supplement = words }
        }
    }
    override func viewWillAppear(_ animated:Bool) {
        super.viewWillAppear(animated)
        let settings = settings()
        // The app may have cleared or edited the learned words since the last time.
        habits?.reload()
        if let habits, habits.snapshot.cleared != settings.cleared { habits.clear(settings.cleared) }
        if hasFullAccess { KeyboardShare.reported = Date() }
        board?.update(settings)
        spoke(board?.session.mode.region ?? "en-US")
        board?.appear()
        resized()
    }
    override func viewWillDisappear(_ animated:Bool) { super.viewWillDisappear(animated); board?.disappear() }
    override func viewWillLayoutSubviews() { super.viewWillLayoutSubviews(); resized() }
    override func textDidChange(_ input:(any UITextInput)?) {
        super.textDidChange(input)
        overrideUserInterfaceStyle = textDocumentProxy.keyboardAppearance == .dark ? .dark : .unspecified
        board?.moved()
    }
    /// Choosing words changes what the row over the keys offers.
    override func selectionDidChange(_ input:(any UITextInput)?) { super.selectionDidChange(input); board?.moved() }
    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        // Mapped word lists come back on their own when they are needed.
        LexiconStore.release(except:Set([board?.session.mode.lexiconName].compactMap { $0 }))
    }

    // MARK: Host

    var target:any TextTarget { document }
    var access:Bool { hasFullAccess }
    var needsGlobe:Bool { needsInputModeSwitchKey }
    var keyboard:UIKeyboardType { textDocumentProxy.keyboardType ?? .default }
    var enter:UIReturnKeyType { textDocumentProxy.returnKeyType ?? .default }
    func nextKeyboard(from view:UIView,with event:UIEvent?) {
        if let event { handleInputModeList(from:view,with:event) } else { advanceToNextInputMode() }
    }
    func hideKeyboard() { dismissKeyboard() }
    func spoke(_ language:String) { primaryLanguage = language }
    func resized() {
        guard let board, view.bounds.width > 0 else { return }
        let screen = view.window?.screen.bounds.size ?? UIScreen.main.bounds.size
        let next = board.measure(view.bounds.width,landscape:screen.width > screen.height && screen.height < 1100 && traitCollection.verticalSizeClass == .compact || traitCollection.userInterfaceIdiom == .pad && screen.width > screen.height,pad:traitCollection.userInterfaceIdiom == .pad)
        if height?.constant != next { height?.constant = next }
    }
}

/// The text field of another app, seen through the small window iOS gives a keyboard.
@MainActor final class DocumentTarget:TextTarget {
    private weak var controller:UIInputViewController?
    private var marked = ""
    init(_ controller:UIInputViewController) { self.controller = controller }
    private var proxy:(any UITextDocumentProxy)? { controller?.textDocumentProxy }
    var before:String {
        let text = proxy?.documentContextBeforeInput ?? ""
        // Some apps report the text that is still being composed.
        return !marked.isEmpty && text.hasSuffix(marked) ? String(text.dropLast(marked.count)) : text
    }
    var after:String { proxy?.documentContextAfterInput ?? "" }
    var selected:String { proxy?.selectedText ?? "" }
    var capitals:UITextAutocapitalizationType { proxy?.autocapitalizationType ?? .sentences }
    var corrects:Bool {
        guard let proxy else { return false }
        if [.no].contains(proxy.autocorrectionType ?? .default) { return false }
        return ![.URL,.emailAddress,.webSearch,.asciiCapable].contains(proxy.keyboardType ?? .default) || proxy.keyboardType == .webSearch
    }
    var sensitive:Bool {
        guard let proxy else { return true }
        return Sensitive.field(secure:proxy.isSecureTextEntry ?? false,content:(proxy.textContentType ?? nil)?.rawValue,keyboard:(proxy.keyboardType ?? .default).rawValue)
    }
    func insert(_ text:String) { proxy?.insertText(text) }
    func deleteBackward() { proxy?.deleteBackward() }
    func mark(_ text:String) { marked = text; proxy?.setMarkedText(text,selectedRange:NSRange(location:text.utf16.count,length:0)) }
    func unmark() { marked = ""; proxy?.unmarkText() }
    func move(_ offset:Int) { proxy?.adjustTextPosition(byCharacterOffset:offset) }
    func unselect() { proxy?.adjustTextPosition(byCharacterOffset:1) }
}
