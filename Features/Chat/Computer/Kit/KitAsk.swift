import UIKit

/// A question. Its words are above and its answers where a thumb reaches them, the one that is meant on top. It lies over the
/// window it is about, or at the bottom of a phone.
@MainActor final class KitAsk:UIView {
    struct Answer { let title:String; var look = KitPressing.Look.soft, off = false, said:((String)->Void)? = nil; var act:(()->Void)? = nil }
    private let veil = UIView(), glass = UIVisualEffectView(effect:glassMaterial(interactive:false)), stack = UIStackView(), scroll = UIScrollView(), low = UIStackView()
    private var on = true, answers:[Answer], escape:Answer?
    /// What somebody writes as an answer, and whether it can be taken like that.
    struct Entry { var text = "", hint = "", keys = UIKeyboardType.default, fits:((String)->Bool)? = nil }
    var from:CGRect?
    /// A question of a program holds up that program and nothing else: these windows wait, and all the rest goes on.
    private var waits:(()->[CGRect])? { didSet { accessibilityViewIsModal = waits == nil } }
    private var held:[CGRect] = []
    private weak var main:UIButton?
    private var field:UITextField?, keys:CGFloat = 0
    @discardableResult static func open(_ host:UIView,title:String,text:String,field:String? = nil,entry:Entry? = nil,answers:[Answer],escape:Int? = nil,over:CGRect? = nil,waits:(()->[CGRect])? = nil,under:UIView? = nil,style:UIUserInterfaceStyle? = nil) -> KitAsk {
        let ask = KitAsk(host.bounds,title,text,entry ?? field.map { Entry(text:$0) },answers,escape); ask.from = over; ask.waits = waits; if let style { ask.overrideUserInterfaceStyle = style }; if let under, under.superview === host { host.insertSubview(ask,belowSubview:under) } else { host.addSubview(ask) }; ask.come(); return ask
    }
    private init(_ frame:CGRect,_ title:String,_ text:String,_ field:Entry?,_ answers:[Answer],_ escape:Int?) {
        self.answers = answers; self.escape = escape.flatMap { answers.indices.contains($0) ? answers[$0] : nil } ?? answers.last
        super.init(frame:frame); autoresizingMask = [.flexibleWidth,.flexibleHeight]; accessibilityViewIsModal = true; accessibilityIdentifier = "kit.ask"
        veil.backgroundColor = UIColor.black.withAlphaComponent(0.28); addSubview(veil); addSubview(glass); glass.roundGlass(30)
        glass.contentView.backgroundColor = TideTheme.floating.color.withAlphaComponent(UIAccessibility.isReduceTransparencyEnabled ? 1 : 0.78); glass.contentView.layer.cornerRadius = 30; glass.contentView.layer.cornerCurve = .continuous
        stack.axis = .vertical; stack.spacing = 8; low.axis = .vertical; low.spacing = 8
        for (words,style,color) in [(title,UIFont.TextStyle.title3,TideTheme.ink.color),(text,.body,TideTheme.secondary.color)] where !words.isEmpty {
            let label = UILabel(); label.text = words; label.font = .face(forTextStyle:style); label.adjustsFontForContentSizeCategory = true; label.textColor = color; label.numberOfLines = 0; stack.addArrangedSubview(label); if style == .title3 { label.accessibilityTraits = .header }
        }
        if let field {
            let one = UITextField(); one.text = field.text; one.keyboardType = field.keys; one.autocorrectionType = .no; one.autocapitalizationType = field.fits == nil ? .sentences : .none; one.smartDashesType = field.fits == nil ? .default : .no; one.attributedPlaceholder = NSAttributedString(string:field.hint,attributes:[.foregroundColor:TideTheme.secondary.color]); one.font = .face(forTextStyle:.body); one.textColor = TideTheme.ink.color; one.tintColor = TideTheme.controlAccent.color; one.clearButtonMode = .whileEditing; one.returnKeyType = .done; one.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.07); one.layer.cornerRadius = 14; one.layer.cornerCurve = .continuous
            one.leftView = UIView(frame:CGRect(x:0,y:0,width:14,height:1)); one.leftViewMode = .always; one.heightAnchor.constraint(equalToConstant:48).isActive = true; one.addAction(UIAction { [weak self] _ in self?.yes() },for:.primaryActionTriggered); one.accessibilityIdentifier = "kit.field"; self.field = one; stack.addArrangedSubview(one)
        }
        scroll.addSubview(stack); scroll.alwaysBounceVertical = false; glass.contentView.addSubview(scroll); glass.contentView.addSubview(low)
        for (at,one) in answers.enumerated() {
            let button = PressFeedbackButton(type:.custom); button.setTitle(one.title,for:.normal); button.titleLabel?.font = .face(forTextStyle:.headline); button.titleLabel?.adjustsFontForContentSizeCategory = true; button.titleLabel?.numberOfLines = 2; button.titleLabel?.textAlignment = .center
            button.setTitleColor(one.look == .main ? TideTheme.onAccent : one.look == .danger ? .white : TideTheme.ink.color,for:.normal); button.backgroundColor = one.look == .main ? TideTheme.controlAccent.color : one.look == .danger ? .systemRed : TideTheme.ink.color.withAlphaComponent(0.08)
            button.layer.cornerRadius = 25; button.layer.cornerCurve = .continuous; button.isEnabled = !one.off; button.alpha = one.off ? 0.4 : 1; button.heightAnchor.constraint(greaterThanOrEqualToConstant:50).isActive = true; button.isPointerInteractionEnabled = true; button.accessibilityIdentifier = "kit.answer.\(at)"
            button.addAction(UIAction { [weak self] _ in self?.choose(one) },for:.touchUpInside); low.addArrangedSubview(button)
            if one.look == .main, !one.off { main = button }
        }
        if let fits = field?.fits, let box = self.field {
            let judge = { [weak self, weak box] in guard let self, let main = self.main else { return }; let good = fits(box?.text ?? ""); main.isEnabled = good; main.alpha = good ? 1 : 0.4 }
            box.addAction(UIAction { _ in judge() },for:.editingChanged); judge()
        }
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews(); veil.frame = bounds
        if let waits {
            held = waits(); let cut = CAShapeLayer(), path = UIBezierPath(); for one in held { path.append(UIBezierPath(roundedRect:one,cornerRadius:16)) }
            cut.path = path.cgPath; veil.layer.mask = cut
        }
        guard glass.transform.isIdentity else { return }
        var all = bounds.inset(by:safeAreaInsets).insetBy(dx:14,dy:14); if field != nil { let top = keyboardLayoutGuide.layoutFrame.minY; if top > 100, top < all.maxY + 10 { all.size.height = top - 12 - all.minY } }
        let wide = min(380,all.width), inner = wide - 48, phone = bounds.width < 500
        let words = stack.systemLayoutSizeFitting(CGSize(width:inner,height:0),withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel).height, answers = low.systemLayoutSizeFitting(CGSize(width:wide - 32,height:0),withHorizontalFittingPriority:.required,verticalFittingPriority:.fittingSizeLevel).height
        let high = min(all.height,24 + words + 20 + answers + 16), middle = from.map { min(all.maxX - wide / 2,max(all.minX + wide / 2,$0.midX)) } ?? all.midX
        glass.frame = CGRect(x:middle - wide / 2,y:phone ? all.maxY - high : min(all.maxY - high,max(all.minY,(from?.midY ?? all.midY) - high / 2)),width:wide,height:high).integral
        scroll.frame = CGRect(x:24,y:24,width:inner,height:high - 60 - answers); stack.frame = CGRect(x:0,y:0,width:inner,height:words); scroll.contentSize = stack.bounds.size; low.frame = CGRect(x:16,y:high - answers - 16,width:wide - 32,height:answers)
    }
    private func come() {
        layoutIfNeeded(); veil.alpha = 0; glass.alpha = 0; let still = UIAccessibility.isReduceMotionEnabled
        glass.transform = still ? .identity : bounds.width < 500 ? CGAffineTransform(translationX:0,y:60) : CGAffineTransform(scaleX:0.92,y:0.92)
        UIView.animate(withDuration:0.32,delay:0,usingSpringWithDamping:0.88,initialSpringVelocity:0,options:.allowUserInteraction) { self.veil.alpha = 1; self.glass.alpha = 1; self.glass.transform = .identity } completion:{ _ in self.setNeedsLayout() }
        UIAccessibility.post(notification:.screenChanged,argument:stack); if let field { field.becomeFirstResponder(); field.selectAll(nil) } else if window?.activeEditor == nil { becomeFirstResponder() }
    }
    private func choose(_ one:Answer) { guard on else { return }; TouchFeedback.shared.play(one.look == .danger ? .warning : .confirm); let text = field?.text ?? ""; close(); one.said?(text); one.act?() }
    func close() { guard on else { return }; on = false; endEditing(true); if isFirstResponder { resignFirstResponder() }; UIView.animate(withDuration:0.16,delay:0,options:.curveEaseOut) { self.veil.alpha = 0; self.glass.alpha = 0 } completion:{ _ in self.removeFromSuperview() } }
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool {
        guard waits != nil else { return super.point(inside:point,with:event) }
        return on && (glass.frame.contains(point) || held.contains { $0.contains(point) })
    }
    override var canBecomeFirstResponder:Bool { on }
    override var keyCommands:[UIKeyCommand]? { [UIKeyCommand(input:"\r",modifierFlags:[],action:#selector(yes)),UIKeyCommand(input:UIKeyCommand.inputEscape,modifierFlags:[],action:#selector(no))] }
    @objc private func yes() { if main?.isEnabled != false, let one = answers.first(where:{ $0.look == .main && !$0.off }) { choose(one) } }
    @objc private func no() { if let escape, !escape.off { choose(escape) } }
    override func accessibilityPerformEscape() -> Bool { no(); return true }
}
