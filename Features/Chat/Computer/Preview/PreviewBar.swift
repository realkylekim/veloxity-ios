import UIKit

/// The controls of a preview: one row of glass with the address in the middle. It lies below on a phone, where the thumb
/// is, and above where there is room.
final class PreviewBar:UIView,UITextFieldDelegate {
    enum Deed { case shrink, back, forward, reload, inspect, address(String), pick(UUID), shut(UUID) }
    var act:((Deed)->Void)?, menu:(()->KitPage)?
    /// Closes or makes smaller, depending on where it is shown.
    var shrinks:(icon:String,name:String)? { didSet { guard shrinks?.icon != oldValue?.icon else { return }; if let shrinks { Self.dress(shrink,shrinks.icon,shrinks.name) }; shrink.isHidden = shrinks == nil; setNeedsLayout() } }
    let address = UITextField(), trace = RequestTrace()
    private let glass = UIVisualEffectView(effect:glassMaterial(interactive:true)), capsule = UIView(), seal = UIImageView()
    private let shrink = PressFeedbackButton(type:.custom), backward = PressFeedbackButton(type:.custom), ahead = PressFeedbackButton(type:.custom), again = PressFeedbackButton(type:.custom)
    private let look = PressFeedbackButton(type:.custom), more = PressFeedbackButton(type:.custom), badge = UILabel(), tabs = PreviewTabs()
    static let row:CGFloat = 52
    private var wide:Bool { bounds.width > 620 }
    var high:CGFloat { Self.row + (tabs.items.count > 1 ? PreviewTabs.high : 0) }

    init() {
        super.init(frame:.zero)
        accessibilityIdentifier = "preview.bar"
        addSubview(glass)
        if UIAccessibility.isReduceTransparencyEnabled { glass.backgroundColor = TideTheme.floating.color }
        for view in [tabs,shrink,backward,ahead,capsule,look,more] as [UIView] { glass.contentView.addSubview(view) }
        capsule.backgroundColor = TideTheme.ink.color.withAlphaComponent(0.07); capsule.layer.cornerCurve = .continuous; capsule.clipsToBounds = true
        for view in [seal,address,again,trace] as [UIView] { capsule.addSubview(view) }
        Self.dress(shrink,"chevron.down","Small window"); Self.dress(backward,"chevron.left","Back"); Self.dress(ahead,"chevron.right","Forward"); Self.dress(again,"arrow.clockwise","Reload"); Self.dress(look,"doc.text.magnifyingglass","Inspector"); Self.dress(more,"ellipsis","More")
        shrink.isHidden = true
        for (button,deed) in [(shrink,Deed.shrink),(backward,.back),(ahead,.forward),(again,.reload),(look,.inspect)] { button.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.detent); self?.act?(deed) },for:.touchUpInside) }
        more.opens { [weak self] in self?.menu?() ?? KitPage() }
        seal.contentMode = .scaleAspectFit; seal.tintColor = TideTheme.secondary.color
        address.font = .face(forTextStyle:.subheadline); address.adjustsFontForContentSizeCategory = true; address.maximumContentSizeCategory = .accessibilityMedium
        address.textColor = TideTheme.ink.color; address.keyboardType = .URL; address.autocorrectionType = .no; address.autocapitalizationType = .none; address.returnKeyType = .go; address.clearButtonMode = .whileEditing; address.delegate = self
        address.accessibilityLabel = ComputerAgent.say("Address"); address.accessibilityIdentifier = "preview.address"
        badge.font = .face(forTextStyle:.caption2); badge.textColor = .white; badge.backgroundColor = .systemRed; badge.textAlignment = .center; badge.clipsToBounds = true; badge.isHidden = true; badge.isUserInteractionEnabled = false
        glass.contentView.addSubview(badge)
        tabs.pick = { [weak self] in self?.act?(.pick($0)) }; tabs.shut = { [weak self] in self?.act?(.shut($0)) }
    }
    required init?(coder:NSCoder) { fatalError() }
    private static func dress(_ button:PressFeedbackButton,_ icon:String,_ name:String) {
        let image = glyph(icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.medium))
        button.setImage(icon == "chevron.left" || icon == "chevron.right" ? image?.imageFlippedForRightToLeftLayoutDirection() : image,for:.normal)
        button.tintColor = TideTheme.ink.color; button.imageView?.contentMode = .scaleAspectFit; button.isPointerInteractionEnabled = true
        button.accessibilityLabel = ComputerAgent.say(name); button.showsLargeContentViewer = true; button.largeContentTitle = ComputerAgent.say(name)
    }
    func read(_ page:PreviewPage,_ pages:[PreviewPage],_ server:LocalServer?) {
        if !address.isEditing { address.text = page.short }
        backward.isEnabled = page.back; ahead.isEnabled = page.forward; backward.alpha = page.back ? 1 : 0.3; ahead.alpha = page.forward ? 1 : 0.3
        again.setImage(glyph(page.loading ? "xmark" : "arrow.clockwise",withConfiguration:UIImage.SymbolConfiguration(pointSize:14,weight:.medium)),for:.normal)
        again.accessibilityLabel = ComputerAgent.say(page.loading ? "Stop loading" : "Reload")
        // Whoever serves it and whether it is there: a full dot runs, an empty one has stopped.
        let gone = page.fault != nil || server?.state == .stopped
        seal.image = glyph(gone ? "circle" : "circle.fill",withConfiguration:UIImage.SymbolConfiguration(pointSize:8,weight:.bold)); seal.tintColor = gone ? TideTheme.secondary.color : .systemGreen
        address.accessibilityValue = (address.text ?? "") + ", " + ComputerAgent.say(gone ? "Stopped" : "Running")
        trace.requests = page.record.requests
        let bad = page.record.errors.count + page.record.console.filter { $0.level == "error" }.count
        badge.text = bad > 99 ? "99" : "\(bad)"; badge.isHidden = bad == 0; look.accessibilityValue = bad == 0 ? nil : ComputerAgent.say("%lld problems",bad)
        let had = tabs.items.count > 1
        tabs.show(pages.map { .init(id:$0.id,title:$0.title.isEmpty ? $0.short : $0.title) },page.id)
        if had != (tabs.items.count > 1) { superview?.setNeedsLayout() }
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds; glass.roundGlass(26); glass.contentView.layer.cornerRadius = 26; glass.contentView.clipsToBounds = true
        let row = Self.row, top = bounds.height - row, side:CGFloat = 44
        tabs.isHidden = tabs.items.count < 2; tabs.frame = CGRect(x:0,y:0,width:bounds.width,height:tabs.isHidden ? 0 : PreviewTabs.high)
        let right = effectiveUserInterfaceLayoutDirection == .rightToLeft
        func put(_ view:UIView,_ x:CGFloat,_ wide:CGFloat,_ high:CGFloat = 44) { view.frame = CGRect(x:right ? bounds.width - x - wide : x,y:top + (row - high) / 2,width:wide,height:high) }
        var x:CGFloat = 4
        if !shrink.isHidden { put(shrink,x,side); x += side }
        put(backward,x,wide ? side : side - 6); x += wide ? side : side - 6
        // Going forward is rare. Without room it is in the menu.
        ahead.isHidden = !wide; if wide { put(ahead,x,side); x += side }
        let end = bounds.width - 4 - side * 2
        put(more,end + side,side); put(look,end,side)
        put(capsule,x + 2,max(60,end - x - 4),38); capsule.layer.cornerRadius = 19
        let inner = capsule.bounds
        func seat(_ view:UIView,_ x:CGFloat,_ wide:CGFloat) { view.frame = CGRect(x:right ? inner.width - x - wide : x,y:0,width:wide,height:inner.height) }
        seat(seal,12,9); seat(again,inner.width - 38,38); seat(address,28,max(20,inner.width - 28 - 38))
        trace.frame = CGRect(x:19,y:inner.height - 2.5,width:max(0,inner.width - 38),height:2.5)
        let size = max(16,badge.intrinsicContentSize.width + 8)
        badge.frame = CGRect(x:look.frame.midX + 3,y:look.frame.minY + 4,width:size,height:16); badge.layer.cornerRadius = 8
    }
    func textFieldDidBeginEditing(_ field:UITextField) { DispatchQueue.main.async { field.selectAll(nil) } }
    func textFieldShouldReturn(_ field:UITextField) -> Bool { let text = field.text ?? ""; field.resignFirstResponder(); act?(.address(text)); return true }
}

/// The open pages, when there is more than one.
final class PreviewTabs:UIScrollView {
    struct Item:Equatable { let id:UUID, title:String }
    static let high:CGFloat = 44
    var pick:((UUID)->Void)?, shut:((UUID)->Void)?
    private(set) var items:[Item] = []
    private var chosen:UUID?, rows:[UUID:Tab] = [:]
    init() { super.init(frame:.zero); showsHorizontalScrollIndicator = false; alwaysBounceHorizontal = false }
    required init?(coder:NSCoder) { fatalError() }
    func show(_ next:[Item],_ on:UUID) {
        guard next != items || on != chosen else { return }
        items = next; chosen = on
        for (id,tab) in rows where !next.contains(where:{ $0.id == id }) { rows[id] = nil; tab.removeFromSuperview() }
        for item in next {
            let tab = rows[item.id] ?? { let made = Tab(); rows[item.id] = made; addSubview(made)
                made.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.tab); self?.pick?(item.id) },for:.touchUpInside)
                made.shut.addAction(UIAction { [weak self] _ in TouchFeedback.shared.play(.retract); self?.shut?(item.id) },for:.touchUpInside); return made }()
            tab.read(item.title,item.id == on)
        }
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard items.count > 1 else { return }
        let each = max(130,min(240,(bounds.width - 12) / CGFloat(items.count))), right = effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (n,item) in items.enumerated() { rows[item.id]?.frame = CGRect(x:6 + CGFloat(right ? items.count - 1 - n : n) * each,y:5,width:each - 4,height:Self.high - 6) }
        contentSize = CGSize(width:12 + each * CGFloat(items.count),height:Self.high)
    }
    private final class Tab:UIControl {
        let label = UILabel(), shut = UIButton(type:.custom)
        init() {
            super.init(frame:.zero)
            layer.cornerCurve = .continuous; layer.cornerRadius = 19
            label.font = .face(forTextStyle:.footnote); label.lineBreakMode = .byTruncatingTail; label.isUserInteractionEnabled = false
            shut.setImage(glyph("xmark",withConfiguration:UIImage.SymbolConfiguration(pointSize:10,weight:.semibold)),for:.normal); shut.accessibilityLabel = ComputerAgent.say("Close tab")
            addSubview(label); addSubview(shut)
            isAccessibilityElement = false; label.isAccessibilityElement = true
        }
        required init?(coder:NSCoder) { fatalError() }
        func read(_ title:String,_ on:Bool) {
            label.text = title; label.textColor = on ? TideTheme.ink.color : TideTheme.secondary.color; shut.tintColor = label.textColor
            backgroundColor = TideTheme.ink.color.withAlphaComponent(on ? 0.1 : 0); label.accessibilityTraits = on ? [.button,.selected] : .button
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            let right = effectiveUserInterfaceLayoutDirection == .rightToLeft
            shut.frame = CGRect(x:right ? 0 : bounds.width - 38,y:0,width:38,height:bounds.height); label.frame = CGRect(x:right ? 38 : 14,y:0,width:max(0,bounds.width - 52),height:bounds.height)
        }
    }
}
