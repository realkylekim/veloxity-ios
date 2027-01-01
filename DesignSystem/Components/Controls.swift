import UIKit


func label(_ title: String, _ role: TideTheme.TypeRole, color: TideTheme.Pigment = TideTheme.ink) -> UILabel {
    let label = UILabel()
    label.text = L10n.string(title, table: .common)
    label.font = role.font
    label.textColor = color.color
    label.numberOfLines = 0
    label.adjustsFontForContentSizeCategory = true
    return label
}

final class GlyphButton: PressFeedbackButton {
    init(_ symbol: String, _ name: String, circle: Bool = false, primary: Bool = false, action: @escaping () -> Void) {
        super.init(frame: .zero)
        iconName = symbol
        let diameter = circle ? TideTheme.circle : TideTheme.hit
        let config = UIImage.SymbolConfiguration(pointSize: primary ? 18 : (circle ? 21 : 19), weight: primary ? .medium : .light)
        if #unavailable(iOS 26) { setImage(glyph(symbol,withConfiguration:config),for:.normal) }
        tintColor = primary ? TideTheme.paper.color : (circle ? TideTheme.ink.color : TideTheme.glyph.color)
        backgroundColor = circle ? (primary ? TideTheme.ink.color : TideTheme.button.color) : .clear
        layer.cornerRadius = diameter / 2
        if #available(iOS 26, *) {
            var glass: UIButton.Configuration = primary ? .prominentGlass().typed : .glass().typed
            glass.cornerStyle = .capsule
            glass.image = glyph( symbol, withConfiguration: config)
            glass.baseForegroundColor = primary ? TideTheme.paper.color : TideTheme.ink.color
            if primary {
                glass.baseBackgroundColor = TideTheme.ink.color
                glass.imageColorTransformer = UIConfigurationColorTransformer { _ in TideTheme.paper.color }
            }
            configuration = glass
            backgroundColor = .clear
        }
        accessibilityLabel = L10n.string(name, table: .common)
        widthAnchor.constraint(equalToConstant: diameter).isActive = true
        heightAnchor.constraint(equalToConstant: diameter).isActive = true
        addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
    required init?(coder: NSCoder) { fatalError() }

}

extension UIViewController {
    /// The controller whose view covers everything around this one.
    var outermost: UIViewController {
        var top = self
        while let parent = top.parent, parent.viewIfLoaded?.window === viewIfLoaded?.window { top = parent }
        return top
    }
}

extension UIView {
    var activeEditor: UIView? {
        if isFirstResponder { return self }
        for child in subviews {
            if let focused = child.activeEditor { return focused }
        }
        return nil
    }
    func install(_ child: UIView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
    }
    func pinEdges(to other: UIView) {
        NSLayoutConstraint.activate([topAnchor.constraint(equalTo: other.topAnchor), bottomAnchor.constraint(equalTo: other.bottomAnchor),
                                     leadingAnchor.constraint(equalTo: other.leadingAnchor), trailingAnchor.constraint(equalTo: other.trailingAnchor)])
    }
}

func glyph(_ name:String, withConfiguration configuration:UIImage.Configuration? = nil) -> UIImage? {
    if name == "dot.journal" { return DotJournalGlyph.image(configuration: configuration) }
    // Without a wish the drawing keeps the 24 points of its grid.
    return UIImage(icon:name,withConfiguration:configuration ?? UIImage.SymbolConfiguration(pointSize:20))?.named(name)
}

enum DotJournalGlyph {
    static func image(pointSize: CGFloat = 19, weight: UIImage.SymbolWeight = .regular) -> UIImage {
        let side = max(16, (pointSize * 1.16).rounded())
        let stroke: CGFloat
        switch weight {
        case .ultraLight, .thin: stroke = max(1.15, side * 0.056)
        case .light: stroke = max(1.30, side * 0.064)
        case .medium, .semibold: stroke = max(1.65, side * 0.080)
        case .bold, .heavy, .black: stroke = max(1.90, side * 0.092)
        default: stroke = max(1.48, side * 0.072)
        }
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { renderer in
            let ctx = renderer.cgContext
            ctx.scaleBy(x: side / 24.0, y: side / 24.0)
            let lineWidth = stroke * (24.0 / side)
            ctx.setStrokeColor(UIColor.black.cgColor)
            ctx.setFillColor(UIColor.black.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            // Architectural closed hardcover codex with bound spine & bottom-right silk bookmark ribbon
            let cover = UIBezierPath(roundedRect: CGRect(x: 4.75, y: 2.75, width: 14.5, height: 17.5), cornerRadius: 3.1)
            cover.lineWidth = lineWidth
            cover.stroke()

            // Spine binding crease
            ctx.move(to: CGPoint(x: 8.6, y: 2.9))
            ctx.addLine(to: CGPoint(x: 8.6, y: 20.1))
            ctx.strokePath()

            // Swallowtail bookmark ribbon peeking past the bottom edge
            let ribbon = UIBezierPath()
            ribbon.move(to: CGPoint(x: 13.8, y: 20.25))
            ribbon.addLine(to: CGPoint(x: 13.8, y: 22.8))
            ribbon.addLine(to: CGPoint(x: 15.25, y: 21.75))
            ribbon.addLine(to: CGPoint(x: 16.7, y: 22.8))
            ribbon.addLine(to: CGPoint(x: 16.7, y: 20.25))
            ribbon.close()
            ribbon.fill()

            // Embossed 4-point chronicle spark on the cover (connects to Dot's core motif)
            let cx: CGFloat = 13.85
            let cy: CGFloat = 11.15
            let rOuter: CGFloat = 2.95
            let rInner: CGFloat = 0.72
            let spark = UIBezierPath()
            spark.move(to: CGPoint(x: cx, y: cy - rOuter))
            spark.addQuadCurve(to: CGPoint(x: cx + rOuter, y: cy), controlPoint: CGPoint(x: cx + rInner, y: cy - rInner))
            spark.addQuadCurve(to: CGPoint(x: cx, y: cy + rOuter), controlPoint: CGPoint(x: cx + rInner, y: cy + rInner))
            spark.addQuadCurve(to: CGPoint(x: cx - rOuter, y: cy), controlPoint: CGPoint(x: cx - rInner, y: cy + rInner))
            spark.addQuadCurve(to: CGPoint(x: cx, y: cy - rOuter), controlPoint: CGPoint(x: cx - rInner, y: cy - rInner))
            spark.close()
            spark.fill()
        }.withRenderingMode(.alwaysTemplate)
    }

    static func image(configuration: UIImage.Configuration?) -> UIImage {
        if let sym = configuration as? UIImage.SymbolConfiguration {
            // Mirror standard medium SF sizing on 19–21pt glyphs
            return image(pointSize: sym.description.contains("pointSize") ? 19.5 : 19, weight: .regular)
        }
        return image()
    }
}

func glassMaterial(interactive:Bool = false) -> UIVisualEffect? {
    if UIAccessibility.isReduceTransparencyEnabled { return nil }
    if #available(iOS 26, *) {
        let glass = UIGlassEffect(style:.regular)
        glass.isInteractive = interactive
        return glass
    }
    return UIBlurEffect(style:.systemMaterial)
}

extension UIVisualEffectView {
    /// Shapes the glass itself. Clipping the view would cut off the edge and
    /// the shadow that the system draws around its glass.
    func roundGlass(_ radius:CGFloat) {
        if #available(iOS 26,*) { cornerConfiguration = .uniformCorners(radius:.fixed(radius)) }
        else {
            clipsToBounds = true
            layer.cornerCurve = .continuous
            layer.cornerRadius = radius
        }
    }
}

/// Dot’s navigation mark stays legible in monochrome, even in a tinted sidebar.
@MainActor enum DotMark {
    static let image = draw(solid:false)
    /// The same face filled in, with the eyes left open.
    static let solid = draw(solid:true)
    /// As large and as thin as the icons of a list.
    static let row = draw(solid:false,side:29,line:1.7)

    private static func draw(solid:Bool,side:CGFloat = 22,line:CGFloat = 1.8) -> UIImage {
        UIGraphicsImageRenderer(size:CGSize(width:side,height:side)).image { renderer in
            let c = renderer.cgContext
            c.scaleBy(x:side / 22,y:side / 22)
            c.setLineWidth(line * 22 / side)
            c.setLineJoin(.round)
            c.setLineCap(.round)
            c.move(to:CGPoint(x:7,y:3.8))
            c.addCurve(to:.init(x:15,y:3.8),control1:.init(x:8.6,y:0.9),control2:.init(x:13.4,y:0.9))
            c.addCurve(to:.init(x:19.3,y:11),control1:.init(x:19,y:3.3),control2:.init(x:21.5,y:7.7))
            c.addCurve(to:.init(x:15,y:18.2),control1:.init(x:21.5,y:14.3),control2:.init(x:19,y:18.7))
            c.addCurve(to:.init(x:7,y:18.2),control1:.init(x:13.4,y:21.1),control2:.init(x:8.6,y:21.1))
            c.addCurve(to:.init(x:2.7,y:11),control1:.init(x:3,y:18.7),control2:.init(x:0.5,y:14.3))
            c.addCurve(to:.init(x:7,y:3.8),control1:.init(x:0.5,y:7.7),control2:.init(x:3,y:3.3))
            c.closePath()
            c.drawPath(using:solid ? .fillStroke : .stroke)
            if solid { c.setBlendMode(.clear) }
            for x:CGFloat in [8.25,13.75] {
                c.move(to:.init(x:x,y:10))
                c.addLine(to:.init(x:x,y:12))
                c.strokePath()
            }
        }.withRenderingMode(.alwaysTemplate)
    }
}

/// Room for the lens: level with the text, inset so it clears the round end of the field.
private final class SearchLens:UIView {
    private let icon:UIImageView
    init(_ icon:UIImageView) {
        self.icon = icon
        super.init(frame:CGRect(x:0,y:0,width:44,height:24))
        isUserInteractionEnabled = false
        addSubview(icon)
    }
    required init?(coder:NSCoder) { fatalError() }
    override var intrinsicContentSize:CGSize { CGSize(width:44,height:24) }
    override func layoutSubviews() {
        super.layoutSubviews()
        icon.frame = CGRect(x:effectiveUserInterfaceLayoutDirection == .rightToLeft ? 8 : bounds.width - 27,y:bounds.midY - 9.5,width:19,height:19)
    }
}

@MainActor func styleSearch(_ field:UISearchTextField,radius:CGFloat = 22) {
    // The lens is as tall as the capitals beside it and drawn as thin as their strokes.
    let icon = UIImageView(image:glyph("magnifyingglass"))
    icon.contentMode = .scaleAspectFit; icon.tintColor = TideTheme.secondary.color
    let lens = SearchLens(icon)
    field.leftView = lens; field.leftViewMode = .always
    field.borderStyle = .none
    field.backgroundColor = .clear
    let material = UIVisualEffectView(effect:glassMaterial(interactive:true)); material.isUserInteractionEnabled = false
    field.insertSubview(material,at:0); material.translatesAutoresizingMaskIntoConstraints = false; material.pinEdges(to:field)
    material.roundGlass(radius)
    applyInputSurface(material, traits:field.traitCollection)
    field.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (field:UISearchTextField,_:UITraitCollection) in applyInputSurface(material,traits:field.traitCollection) }
}

/// Shared layout for empty rooms, failed requests and an initial load.
final class WorkspaceState:UIView {
    private(set) var incognito:IncognitoIntro?
    init(_ symbol:String,_ title:String,_ detail:String,loading:Bool = false,start:(()->Void)? = nil,retry:(()->Void)? = nil) {
        super.init(frame:.zero)
        let stack = UIStackView()
        stack.axis = .vertical; stack.alignment = .center; stack.spacing = 8
        // A keyboard, a folded window or large text may leave less room than
        // the empty state needs. Center if it fits, scroll only the excess.
        let scroll = UIScrollView()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        install(scroll)
        scroll.pinEdges(to:self)
        scroll.install(stack)
        let content = scroll.contentLayoutGuide, frame = scroll.frameLayoutGuide
        let fit = content.heightAnchor.constraint(equalTo:frame.heightAnchor)
        fit.priority = .defaultLow
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalTo:frame.widthAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo:frame.heightAnchor),fit,
            stack.centerYAnchor.constraint(equalTo:content.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo:content.topAnchor,constant:16),
            stack.bottomAnchor.constraint(lessThanOrEqualTo:content.bottomAnchor,constant:-16),
            stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:28),
            stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-28)
        ])
        if symbol == "temporary" {
            let intro = IncognitoIntro(title,detail) {
                if let url = URL(string:"https://veloxity.si/legal/privacy") { UIApplication.shared.open(url) }
            }
            stack.addArrangedSubview(intro)
            incognito = intro
            return
        }
        let drawing = InkSketch.kind(for:symbol)
        let mark:UIView
        if let drawing { mark = InkSketch(drawing,side:104) } else {
            let image = UIImageView(image:glyph(symbol))
            image.tintColor = TideTheme.ink.color
            image.contentMode = .scaleAspectFit
            image.heightAnchor.constraint(equalToConstant:38).isActive = true
            image.widthAnchor.constraint(equalTo:image.heightAnchor).isActive = true
            mark = image
        }
        stack.addArrangedSubview(mark)
        stack.setCustomSpacing(16,after:mark)
        let headline = label(title,.prompt)
        if drawing != nil { headline.font = TideTheme.serif(24,.regular,.title2) }
        headline.textAlignment = .center; headline.accessibilityTraits.insert(.header)
        stack.addArrangedSubview(headline)
        if !detail.isEmpty {
            let description = label(detail,.caption,color:TideTheme.reply)
            description.textAlignment = .center; description.numberOfLines = 4
            stack.addArrangedSubview(description)
        }
        if let start {
            var config = UIButton.Configuration.filled().typed
            config.cornerStyle = .capsule
            config.title = L10n.string("Start a chat", table: .common)
            config.contentInsets = .init(top:12,leading:20,bottom:12,trailing:20)
            config.baseForegroundColor = TideTheme.paper.color
            config.baseBackgroundColor = TideTheme.ink.color
            stack.setCustomSpacing(18,after:stack.arrangedSubviews.last!)
            stack.addArrangedSubview(UIButton(configuration:config,primaryAction:UIAction { _ in start() }))
        }
        if loading {
            let activity = UIActivityIndicatorView(style:.medium); stack.addArrangedSubview(activity); activity.startAnimating()
        }
        if let retry {
            var config = UIButton.Configuration.gray().typed
            if #available(iOS 26,*) { config = .glass().typed }
            config.title = L10n.string("Retry", table: .common)
            config.image = glyph("retry")
            config.imagePadding = 8
            config.contentInsets = .init(top:12,leading:18,bottom:12,trailing:18)
            config.baseForegroundColor = TideTheme.ink.color
            stack.setCustomSpacing(12,after:stack.arrangedSubviews.last!)
            stack.addArrangedSubview(UIButton(configuration:config,primaryAction:UIAction { _ in retry() }))
        }
    }
    required init?(coder:NSCoder) { fatalError() }
}

extension UIButton.Configuration {
    static func tideGlass(primary:Bool = false) -> Self {
        if #available(iOS 26.0,*), !UIAccessibility.isReduceTransparencyEnabled {
            return primary ? .prominentGlass().typed : .glass().typed
        }
        var result = primary ? Self.filled().typed : .tinted().typed
        result.cornerStyle = .capsule
        result.baseBackgroundColor = primary ? TideTheme.controlAccent.color : TideTheme.button.color
        if !primary { result.background.backgroundColor = TideTheme.button.color }
        return result
    }
}
