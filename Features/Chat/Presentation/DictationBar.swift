import UIKit

/// The composer while it listens. Discard, a running trace of the voice, stop,
/// and send share the pill, so nothing moves when recording begins.
final class DictationBar:UIStackView {
    enum Ending { case cancel, stop, send }
    var finish:((Ending)->Void)?
    let wave = VoiceTrace()
    private(set) lazy var stop = button("stop.fill","Stop dictation",.stop)

    init() {
        super.init(frame:.zero)
        alignment = .center
        insetsLayoutMarginsFromSafeArea = false
        isLayoutMarginsRelativeArrangement = true
        accessibilityIdentifier = "dictation"
        let cancel = button("xmark","Cancel dictation",.cancel)
        let send = button("arrow.up","Send message",.send)
        send.fill = TideTheme.controlAccent.color
        send.tintColor = TideTheme.onAccent
        [cancel,wave,stop,send].forEach(addArrangedSubview)
    }
    required init(coder:NSCoder) { fatalError() }

    private func button(_ symbol:String,_ name:String,_ ending:Ending) -> SendButton {
        let button = SendButton(type:.custom)
        button.capsuleSize = TideTheme.composerDisc
        button.fill = TideTheme.disc
        button.tintColor = TideTheme.ink.color
        button.setImage(UIImage(icon:symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:ending == .stop ? 13 : 16,weight:.semibold)),for:.normal)
        button.accessibilityLabel = L10n.string(name,table:.common)
        button.accessibilityIdentifier = "dictation-\(ending)"
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant:TideTheme.hit),
            button.heightAnchor.constraint(equalToConstant:TideTheme.hit)
        ])
        button.addAction(UIAction { [weak self] _ in
            TouchFeedback.shared.play(ending == .send ? .send : ending == .stop ? .confirm : .cancel)
            self?.finish?(ending)
        },for:.touchUpInside)
        return button
    }
}

/// Dots for silence, bars for speech. New marks enter beside the stop button
/// and travel toward the start of the line.
final class VoiceTrace:UIView {
    private static let pitch:CGFloat = 6, thickness:CGFloat = 2.6, rate:Double = 11
    private var marks:[CGFloat] = []
    private var latest:CGFloat = 0
    private var phase:CGFloat = 0
    private var previous:CFTimeInterval = 0
    private var link:CADisplayLink?

    override init(frame:CGRect) {
        super.init(frame:frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = L10n.string("Listening",table:.common)
        accessibilityTraits = .updatesFrequently
        setContentHuggingPriority(.init(1),for:.horizontal)
        setContentCompressionResistancePriority(.init(1),for:.horizontal)
        heightAnchor.constraint(equalToConstant:28).isActive = true
    }
    required init?(coder:NSCoder) { fatalError() }

    /// Hold the loudest value heard since the last mark.
    func hear(_ level:CGFloat) { latest = max(latest,level) }

    func run(_ on:Bool) {
        guard on != (link != nil) else { return }
        link?.invalidate()
        link = nil
        guard on else { return }
        marks = []
        latest = 0
        phase = 0
        previous = CACurrentMediaTime()
        let link = CADisplayLink(target:self,selector:#selector(tick(_:)))
        link.add(to:.main,forMode:.common)
        self.link = link
    }
    override func willMove(toWindow window:UIWindow?) {
        super.willMove(toWindow:window)
        if window == nil { run(false) }
    }
    @objc private func tick(_ link:CADisplayLink) {
        phase += CGFloat((link.timestamp - previous) * Self.rate)
        previous = link.timestamp
        let stepped = phase >= 1
        while phase >= 1 {
            phase -= 1
            marks.append(latest)
            latest = 0
        }
        if marks.count > 200 { marks.removeFirst(marks.count - 200) }
        if stepped || !UIAccessibility.isReduceMotionEnabled { setNeedsDisplay() }
    }
    override func draw(_ rect:CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let ink = TideTheme.ink.color.resolvedColor(with:traitCollection)
        let mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let span = min(bounds.width - 12,204)
        let shift = UIAccessibility.isReduceMotionEnabled ? 0 : phase
        var index = 0
        while true {
            let travelled = (CGFloat(index) + shift) * Self.pitch
            guard travelled <= span else { break }
            let level = index < marks.count ? marks[marks.count - 1 - index] : 0
            let height = max(Self.thickness,Self.thickness + (min(1,level) * (bounds.height * 0.72 - Self.thickness)).rounded())
            let distance = 8 + travelled
            let x = mirrored ? distance : bounds.width - distance
            // Marks grow in at one end and leave quietly at the other.
            let edge = min(1,(span - travelled) / 36,(travelled + 3) / Self.pitch)
            context.setFillColor(ink.withAlphaComponent(max(0,edge) * (level > 0.02 ? 1 : 0.62)).cgColor)
            let box = CGRect(x:x - Self.thickness / 2,y:(bounds.height - height) / 2,width:Self.thickness,height:height)
            context.addPath(CGPath(roundedRect:box,cornerWidth:Self.thickness / 2,cornerHeight:Self.thickness / 2,transform:nil))
            context.fillPath()
            index += 1
        }
    }
}

/// One dictation from the first word to the composer. Home, conversations and
/// incognito chats share the same three ways to end it.
@MainActor final class Dictation {
    private let speech:VoiceDraft
    private weak var dock:GlassInput?
    private var original = ""
    private var ending:DictationBar.Ending?
    private var deadline:Task<Void,Never>?
    private var heard = false
    /// Redraw the composer after any change.
    var changed:(()->Void)?
    var send:(()->Void)?
    var failed:((String)->Void)?

    init(_ speech:VoiceDraft,_ dock:GlassInput) {
        self.speech = speech
        self.dock = dock
        speech.onText = { [weak self] phrase in
            guard let self, let dock = self.dock else { return }
            heard = true
            var value = original.isEmpty ? phrase : original + " " + phrase
            while value.utf16.count > 16000 { value.removeLast() }
            dock.textView.text = value
            changed?()
        }
        speech.onLevel = { [weak dock] level in dock?.dictation.wave.hear(level) }
        speech.onState = { [weak self] active in
            guard let self else { return }
            self.dock?.listen(active)
            changed?()
            // A result follows in this same call. Anything else that stops the
            // microphone, such as leaving the page, must never send later.
            if !active { DispatchQueue.main.async { [weak self] in
                guard let self, !self.speech.active else { return }
                ending = nil
                deadline?.cancel()
            } }
        }
        speech.onFinal = { [weak self] _ in self?.complete() }
        speech.onError = { [weak self] message in
            guard let self else { return }
            // Words already on screen survive a recognizer that ends early.
            if ending != nil, heard { complete(); return }
            ending = nil
            failed?(message)
        }
        dock.dictation.finish = { [weak self] in self?.end($0) }
    }
    func start() {
        guard !speech.active, let dock else { return }
        deadline?.cancel()
        ending = nil
        heard = false
        original = (dock.textView.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        dock.clearCompletion()
        Task { await speech.start() }
    }
    func end(_ how:DictationBar.Ending) {
        guard speech.active else { speech.stop(); return }
        if how == .cancel || !heard {
            speech.stop()
            dock?.textView.text = original
            changed?()
            return
        }
        guard ending == nil else { return }
        ending = how
        // Let the recognizer hear the last word, but never wait on it for long.
        speech.finishUtterance()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(1200)) } catch { return }
            guard let self, ending != nil else { return }
            let how = ending
            speech.stop()
            ending = how
            complete()
        }
    }
    private func complete() {
        deadline?.cancel()
        let how = ending
        ending = nil
        changed?()
        if how == .send { send?() }
        else { UIAccessibility.post(notification:.layoutChanged,argument:dock) }
    }
}
