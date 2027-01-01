import GameController
import UIKit

/// How a finger becomes a mouse.
enum HandWay:String,CaseIterable {
    /// The place under the finger is the place that is meant.
    case touch
    /// The whole screen is a trackpad, and the pointer moves from where it is.
    case trackpad
    /// As the trackpad, but slow and enlarged, for small things.
    case fine
    static var chosen:HandWay {
        get { UserDefaults.standard.string(forKey:"computer.hands").flatMap(HandWay.init) ?? .touch }
        set { UserDefaults.standard.set(newValue.rawValue,forKey:"computer.hands") }
    }
}

/// The person's hands on a computer: fingers, a mouse or trackpad, and any keyboard. It sits on top of the picture and is
/// only awake while the person has taken over.
final class ScreenHands:UIView,UIGestureRecognizerDelegate {
    enum Target { case none, screen(any ComputerScreen), terminal(ComputerTerminal) }
    var target = Target.none { didSet {
        if case .none = target { _ = resignFirstResponder(); rest(); keys.forget() }
        // Only now it can be told where the pointer is.
        if let screen { if told !== screen, span != .zero { told = screen; screen.point(at,[]) } } else { told = nil }
        if case .terminal = target { keyRow.terminal = true } else { keyRow.terminal = false }
    } }
    var way = HandWay.chosen { didSet { if way != oldValue, fixed == nil { HandWay.chosen = way; rest(); calm(); moved?(at) } } }
    /// From a place on this view to one on the computer.
    var place:((CGPoint)->CGPoint?)?
    /// How many pixels of the computer one point is.
    var pixels:(()->CGFloat)?
    var zoomed:(()->Bool)?
    /// Moves the picture under a finger. False once its edge is reached.
    var slide:((CGPoint)->Bool)?
    /// The pointer is somewhere else now, so the picture may have to follow.
    var moved:((CGPoint)->Void)?
    /// Where the pointer is, in pixels of the computer.
    private(set) var at = CGPoint.zero { didSet { if at != oldValue, let twin, twin.at != at { twin.at = at } } }
    /// Another place for fingers that moves the same pointer.
    weak var twin:ScreenHands?
    /// This one is always used in one way.
    var fixed:HandWay? { didSet { if let fixed { way = fixed; calm() } } }
    let keys = HeldKeys()
    /// Where a finger carries something on the computer, and nothing once it lets go.
    var dragged:((CGPoint?)->Void)?
    /// Three fingers go through the windows here. Undo and copy have their own keys.
    override var editingInteractionConfiguration:UIEditingInteractionConfiguration { .none }
    /// The word in the making, see `HandsText`.
    var marked = "", cursor = 0, composing:((String,CGPoint)->Void)?
    weak var inputDelegate:(any UITextInputDelegate)?
    lazy var tokenizer:any UITextInputTokenizer = UITextInputStringTokenizer(textInput:self)
    /// Where the last word went, on this view.
    var caret:CGRect { CGRect(x:bounds.midX,y:bounds.maxY - 40,width:2,height:24) }
    /// Somebody is about to paste.
    var pasting:(()->Void)?
    private lazy var keyRow = KeyRow(keys,{ [weak self] in self?.send($0) },{ [weak self] in _ = self?.resignFirstResponder() })
    /// Keys on the screen came although a keyboard is said to be connected, as it is in a simulator or with a keyboard that is only a remote.
    static var soft = false { didSet { if soft != oldValue { NotificationCenter.default.post(name:turned,object:nil) } } }
    static let turned = Notification.Name("ScreenHands.turned")
    static var real:Bool { GCKeyboard.coalesced != nil && !soft }
    private let wheels = UIPanGestureRecognizer(), carry = UIPanGestureRecognizer(), press = UILongPressGestureRecognizer(), mouse = UIPanGestureRecognizer()

    override init(frame:CGRect) {
        super.init(frame:frame)
        isMultipleTouchEnabled = true
        let tap = UITapGestureRecognizer(target:self,action:#selector(tap(_:))), two = UITapGestureRecognizer(target:self,action:#selector(menu(_:))), hover = UIHoverGestureRecognizer(target:self,action:#selector(hover(_:)))
        two.numberOfTouchesRequired = 2
        press.addTarget(self,action:#selector(press(_:))); calm()
        let fingers = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
        press.allowedTouchTypes = fingers
        carry.addTarget(self,action:#selector(carry(_:))); carry.maximumNumberOfTouches = 1; carry.allowedTouchTypes = fingers
        wheels.addTarget(self,action:#selector(turn(_:))); wheels.minimumNumberOfTouches = 2; wheels.maximumNumberOfTouches = 2; wheels.allowedScrollTypesMask = .all; wheels.allowedTouchTypes = fingers
        // A real mouse and a pencil press at once and have no need to wait for anything.
        mouse.addTarget(self,action:#selector(drag(_:))); mouse.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.indirectPointer.rawValue),NSNumber(value:UITouch.TouchType.pencil.rawValue)]
        pencil = PencilTools(self)
        for one in [tap,two,press,carry,wheels,mouse,hover] { one.delegate = self; addGestureRecognizer(one) }
        accessibilityLabel = ComputerAgent.say("Screen")
        isAccessibilityElement = true; accessibilityTraits = .allowsDirectInteraction
    }
    required init?(coder:NSCoder) { fatalError() }
    func gestureRecognizer(_ one:UIGestureRecognizer,shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool { one is UIHoverGestureRecognizer || other is UIHoverGestureRecognizer }
    /// While a pencil works, the hand beside it does not press anything. Two fingers still move the picture.
    override func gestureRecognizerShouldBegin(_ one:UIGestureRecognizer) -> Bool { one !== press || pencil?.palm != true }
    private(set) var pencil:PencilTools?
    enum Deed { case press(CGPoint,ScreenButtons), key(String) }
    /// Hears what the person does here, while they show something to their Dots.
    var did:((Deed)->Void)?
    /// The other button, where the pointer is.
    func second() { click(.right) }
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent?) { pencil?.touched(touches); glide = .zero; super.touchesBegan(touches,with:event) }

    /// Whoever moves the pointer slowly and with care does not mean to hold anything: there a finger has to lie still.
    private func calm() { press.minimumPressDuration = way == .touch ? 0.3 : 0.4; press.allowableMovement = way == .touch ? 10 : 2.5 }

    // MARK: Pressing

    /// The pointer begins in the middle and keeps its place when the desktop changes its size.
    /// The computer hears where that is, or it goes on drawing a pointer of its own.
    func start(on size:CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        if span == .zero { at = CGPoint(x:size.width / 2,y:size.height / 2) } else if span != size { at = CGPoint(x:at.x * size.width / span.width,y:at.y * size.height / span.height) }
        if span != size { span = size; screen?.point(at,[]) }
        moved?(at)
    }
    private var span = CGSize.zero
    private weak var told:(any ComputerScreen)?
    /// Another computer, so nothing is known about its pointer.
    func arrive() { span = .zero; at = .zero }
    private var screen:(any ComputerScreen)? { if case .screen(let screen) = target { screen } else { nil } }
    private func click(_ button:ScreenButtons) {
        guard let screen else { return }
        let held = keys.take(); did?(.press(at,button))
        for key in held { screen.key(key,down:true) }
        screen.point(at,[]); screen.point(at,button)
        let at = at
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.04) { screen.point(at,[]); for key in held.reversed() { screen.key(key,down:false) } }
    }
    var typing:((Bool)->Void)?, typed:(()->Void)?
    override func becomeFirstResponder() -> Bool { let on = super.becomeFirstResponder(); if on { typing?(true) }; return on }
    override func resignFirstResponder() -> Bool { clear(); let off = super.resignFirstResponder(); if off { typing?(false) }; return off }
    /// A terminal is only typed to, so touches go through to its lines.
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool { screen != nil && super.point(inside:point,with:event) }
    /// Where a finger points: at what is under it, or at the pointer.
    private func aim(_ one:UIGestureRecognizer,_ real:Bool = false) -> Bool {
        if way != .touch, !real { return true }
        guard let point = place?(one.location(in:self)) else { return false }
        at = point; moved?(at)
        return true
    }
    @objc private func tap(_ tap:UITapGestureRecognizer) {
        guard screen != nil, aim(tap,tap.buttonMask != [] || pencil?.palm == true) else { return }
        click(tap.buttonMask.contains(.secondary) ? .right : .left)
        // With a real keyboard what was pressed is also what one types into. Without one the keys on the screen stay away until asked for.
        if Self.real, !isFirstResponder { _ = becomeFirstResponder() }
    }
    @objc private func menu(_ tap:UITapGestureRecognizer) { guard aim(tap) else { return }; TouchFeedback.shared.play(.detent); click(.right) }
    /// Held and then moved, it drags. Held and let go, it opens the menu of that place.
    private var dragging = false, from = CGPoint.zero, finger = CGPoint.zero
    @objc private func press(_ press:UILongPressGestureRecognizer) {
        guard let screen else { return }
        let now = press.location(in:self)
        switch press.state {
        case .began:
            guard aim(press) else { press.isEnabled = false; press.isEnabled = true; return }
            TouchFeedback.shared.play(.confirm)
            dragging = false; from = now; finger = now; screen.point(at,[])
        case .changed:
            if !dragging {
                guard hypot(now.x - from.x,now.y - from.y) > 6 else { return }
                dragging = true; screen.point(at,.left); run()
            }
            if way == .touch { finger = now; if let point = place?(now) { at = point } } else { step(CGPoint(x:now.x - finger.x,y:now.y - finger.y),0); finger = now }
            screen.point(at,.left); moved?(at); if way == .touch { dragged?(now) }
        case .ended: dragged?(nil); if dragging { screen.point(at,[]) } else { click(.right) }; dragging = false
        case .cancelled,.failed: dragged?(nil); if dragging { screen.point(at,[]) }; dragging = false
        default: break
        }
    }
    @objc private func drag(_ pan:UIPanGestureRecognizer) {
        // Over the side there is nothing of the computer. What is carried waits there for the workspace to open.
        guard let screen, let point = place?(pan.location(in:self)) else { dragged?(pan.state == .changed ? pan.location(in:self) : nil); if pan.state == .ended || pan.state == .cancelled { screen?.point(at,[]) }; return }
        at = point
        let over = pan.state == .ended || pan.state == .cancelled; screen.point(at,over ? [] : .left); dragged?(over ? nil : pan.location(in:self))
    }
    @objc private func hover(_ hover:UIHoverGestureRecognizer) { if let screen, let point = place?(hover.location(in:self)) { at = point; screen.point(point,[]) } }

    // MARK: Moving

    /// Slow fingers move the pointer exactly, quick ones carry it across the screen.
    private func step(_ by:CGPoint,_ speed:CGFloat) {
        let one = pixels?() ?? 1, share = way == .fine ? 0.34 : HandMath.gain(speed)
        at.x += by.x * one * share; at.y += by.y * one * share
        if case .screen(let screen) = target { at.x = min(screen.size.width - 1,max(0,at.x)); at.y = min(screen.size.height - 1,max(0,at.y)) }
    }
    @objc private func carry(_ pan:UIPanGestureRecognizer) {
        guard let screen else { return }
        let by = pan.translation(in:self), speed = pan.velocity(in:self)
        if way == .touch {
            // As on the phone itself: a finger moves what is on the screen. An enlarged picture comes first.
            if zoomed?() == true { pan.setTranslation(.zero,in:self); if slide?(by) == false { roll(by) }; if pan.state == .ended { fling(speed,wheel:false) } } else { turn(pan) }
            return
        }
        guard pan.state == .began || pan.state == .changed else { return }
        pan.setTranslation(.zero,in:self)
        step(by,hypot(speed.x,speed.y))
        screen.point(at,[]); moved?(at)
    }
    private var wheel = CGPoint.zero
    @objc private func turn(_ pan:UIPanGestureRecognizer) {
        guard screen != nil else { return }
        if pan.state == .began { wheel = .zero; _ = aim(pan,pan.numberOfTouches == 0) }
        let by = pan.translation(in:self)
        pan.setTranslation(.zero,in:self)
        roll(by)
        if pan.state == .ended { fling(pan.velocity(in:self),wheel:true) }
    }
    private func roll(_ by:CGPoint) {
        guard let screen else { return }
        wheel.x -= by.x; wheel.y -= by.y
        let across = Int(wheel.x / HandMath.notch), down = Int(wheel.y / HandMath.notch)
        guard across != 0 || down != 0 else { return }
        wheel.x -= CGFloat(across) * HandMath.notch; wheel.y -= CGFloat(down) * HandMath.notch
        screen.wheel(at,across:across,down:down)
    }
    /// What was set going runs out by itself, and a finger stops it.
    private var glide = CGPoint.zero, wheeling = false, link:CADisplayLink?
    private final class Beat:NSObject { weak var hands:ScreenHands?; init(_ hands:ScreenHands) { self.hands = hands }; @objc func tick(_ link:CADisplayLink) { if let hands { hands.beat(link.targetTimestamp - link.timestamp) } else { link.invalidate() } } }
    private func fling(_ speed:CGPoint,wheel:Bool) {
        guard hypot(speed.x,speed.y) > 220, !UIAccessibility.isReduceMotionEnabled else { return }
        glide = speed; wheeling = wheel; run()
    }
    private func run() { if link == nil { let made = CADisplayLink(target:Beat(self),selector:#selector(Beat.tick(_:))); made.add(to:.main,forMode:.common); link = made } }
    private func rest() { glide = .zero; dragging = false; link?.invalidate(); link = nil }
    private func beat(_ time:CFTimeInterval) {
        if dragging, way == .touch {
            // At the edge of what can be seen the rest comes in by itself.
            let push = HandMath.edge(finger,bounds.inset(by:safeAreaInsets))
            if push != .zero, slide?(CGPoint(x:push.x * time,y:push.y * time)) == true, let point = place?(finger) { at = point; screen?.point(at,.left) }
            return
        }
        guard !dragging, hypot(glide.x,glide.y) > 24 else { if !dragging { rest() }; return }
        let by = CGPoint(x:glide.x * time,y:glide.y * time), slow = CGFloat(pow(0.12,time))
        glide.x *= slow; glide.y *= slow
        if wheeling { roll(by) } else if slide?(by) == false { rest() }
    }

    // MARK: Keys

    var hasText:Bool { true }
    var autocorrectionType:UITextAutocorrectionType { get { .no } set {} }
    var autocapitalizationType:UITextAutocapitalizationType { get { .none } set {} }
    var smartQuotesType:UITextSmartQuotesType { get { .no } set {} }
    var keyboardAppearance:UIKeyboardAppearance { get { .dark } set {} }
    var smartDashesType:UITextSmartDashesType { get { .no } set {} }
    override var canBecomeFirstResponder:Bool { if case .none = target { false } else { true } }
    override var inputAccessoryView:UIView? { keyRow }
    /// With a real keyboard only this row is there, and the system does not count all of it.
    var rowHigh:CGFloat { isFirstResponder ? keyRow.bounds.height : 0 }
    /// The last letter that was a command, and when.
    var commanded:(letter:Character,at:CFTimeInterval)?
    /// Something other than shift is held, so that a letter is a command.
    var commanding:Bool { !keys.names.filter { $0 != "shift" }.isEmpty }
    func insertText(_ text:String) { clear(); for letter in text { send(String(letter)) } }
    func deleteBackward() { if marked.isEmpty { send("backspace") } else { marked.removeLast(); cursor = (marked as NSString).length; composing?(marked,at) } }
    /// "ctrl+shift+t", one key, or one letter, together with what is held.
    func send(_ key:String) { let more = keys.names; send(key,more); keys.used() }
    private func send(_ key:String,_ more:[String]) {
        let combined = key.count > 1 && key.contains("+")
        switch target {
        case .none: break
        case .screen(let screen):
            typed?(); did?(.key(more.isEmpty ? key : (more + [key]).joined(separator:"+")))
            guard !more.isEmpty || key.count > 1 || key == "\n" else { screen.letter(Character(key)); return }
            let last = combined ? ScreenKey.combination(key) : ScreenKey.named(key == "\n" ? "enter" : key).map { [$0] }
            guard let last else { return }
            if key.lowercased() == "v" && more.contains(where:{ $0 == "ctrl" || $0 == "super" }) || key == "ctrl+v" { pasting?() }
            // The way of Apple's keyboards and the way of Linux mean the same here.
            let all = more.map { $0 == "super" && changes && Self.usual.contains(key) ? "ctrl" : $0 }.compactMap(ScreenKey.named).filter { !last.contains($0) } + last
            for one in all { screen.key(one,down:true) }
            for one in all.reversed() { screen.key(one,down:false) }
        case .terminal(let terminal):
            let name = (more + [key == "\n" ? "enter" : key]).joined(separator:"+")
            guard let bytes = more.isEmpty && key.count == 1 && key != "\n" ? Data(key.utf8) : TerminalKeys.bytes(name,application:terminal.grid.arrowsApplication) else { return }
            Task { try? await terminal.type(bytes) }
        }
    }
    var command:((String,UIKeyModifierFlags,Bool)->Bool)?
    /// A computer that is no Mac takes cmd+c for something else, so the usual ones become ctrl.
    var changes = false
    private static let usual:Set<String> = ["c","v","x","a","z","s","f","n","o","p","t","w","y","q","r","b","i","u"]
    override func pressesBegan(_ presses:Set<UIPress>,with event:UIPressesEvent?) { if !hard(presses,true) { super.pressesBegan(presses,with:event) } }
    override func pressesEnded(_ presses:Set<UIPress>,with event:UIPressesEvent?) { if !hard(presses,false) { super.pressesEnded(presses,with:event) } }
    override func pressesCancelled(_ presses:Set<UIPress>,with event:UIPressesEvent?) { if !hard(presses,false) { super.pressesCancelled(presses,with:event) } }
    /// A real keyboard: keys that carry no letter, and combinations. Letters arrive through `insertText`, in the person's layout.
    private func hard(_ presses:Set<UIPress>,_ down:Bool) -> Bool {
        var took = false
        for key in presses.compactMap(\.key) {
            let special = Self.special[key.keyCode], held = key.modifierFlags.intersection([.control,.alternate,.command])
            guard let name = special ?? (held.isEmpty ? nil : key.charactersIgnoringModifiers.lowercased()), !name.isEmpty else { continue }
            took = true
            // Some belong to this app: the ones for all windows, desktops and the palette.
            if command?(name,key.modifierFlags,down) == true { continue }
            guard down else { continue }
            send(name,[(UIKeyModifierFlags.control,"ctrl"),(.alternate,"alt"),(.command,"super"),(.shift,"shift")].filter { key.modifierFlags.contains($0.0) }.map(\.1))
        }
        return took
    }
    static let special:[UIKeyboardHIDUsage:String] = [.keyboardEscape:"escape",.keyboardTab:"tab",.keyboardUpArrow:"up",.keyboardDownArrow:"down",.keyboardLeftArrow:"left",.keyboardRightArrow:"right",.keyboardHome:"home",.keyboardEnd:"end",.keyboardPageUp:"pageup",.keyboardPageDown:"pagedown",.keyboardDeleteForward:"delete",
        .keyboardF1:"f1",.keyboardF2:"f2",.keyboardF3:"f3",.keyboardF4:"f4",.keyboardF5:"f5",.keyboardF6:"f6",.keyboardF7:"f7",.keyboardF8:"f8",.keyboardF9:"f9",.keyboardF10:"f10",.keyboardF11:"f11",.keyboardF12:"f12"]
}

/// What hands need to calculate, apart from any view.
enum HandMath {
    /// Points a finger moves for one notch of a wheel.
    static let notch:CGFloat = 22
    static func gain(_ speed:CGFloat) -> CGFloat { 0.85 + min(2.1,pow(max(0,speed - 60) / 900,1.15) * 1.6) }
    /// How quickly the picture comes in, in points a second, when a finger that drags is near an edge.
    static func edge(_ point:CGPoint,_ area:CGRect,zone:CGFloat = 44,most:CGFloat = 620) -> CGPoint {
        func one(_ at:CGFloat,_ low:CGFloat,_ high:CGFloat) -> CGFloat {
            if at < low + zone { return min(1,(low + zone - at) / zone) * most }
            if at > high - zone { return -min(1,(at - high + zone) / zone) * most }
            return 0
        }
        return CGPoint(x:one(point.x,area.minX,area.maxX),y:one(point.y,area.minY,area.maxY))
    }
    /// Where the picture has to be so that a place on it can be seen. All in points, `slide` is measured from the middle.
    static func follow(_ point:CGPoint,_ picture:CGRect,in room:CGRect,edge:CGFloat = 56) -> CGPoint {
        let inner = room.insetBy(dx:min(edge,room.width / 3),dy:min(edge,room.height / 3))
        let x = point.x < inner.minX ? inner.minX - point.x : point.x > inner.maxX ? inner.maxX - point.x : 0
        let y = point.y < inner.minY ? inner.minY - point.y : point.y > inner.maxY ? inner.maxY - point.y : 0
        return CGPoint(x:picture.width > room.width ? x : 0,y:picture.height > room.height ? y : 0)
    }
}
