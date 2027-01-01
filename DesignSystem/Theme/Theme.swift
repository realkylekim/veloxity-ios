import UIKit

/// Shared native palette and interaction geometry.
enum TideTheme {
    struct Pigment {
        let light: String
        let dark: String
        init(_ light: String, _ dark: String? = nil) {
            self.light = light
            self.dark = dark ?? light
        }
        var color: UIColor {
            UIColor { traits in
                let hex = traits.userInterfaceStyle == .dark ? dark : light
                let value = UInt32(hex, radix: 16)!
                return UIColor(red: CGFloat(value >> 16) / 255,
                               green: CGFloat(value >> 8 & 255) / 255,
                               blue: CGFloat(value & 255) / 255, alpha: 1)
            }
        }
    }

    static let paper = Pigment("FFFFFF", "181818")
    static let ink = Pigment("17181A", "F7F7F8")
    static let reply = Pigment("585B62", "B6B8BE")
    static let secondary = Pigment("63666B", "ADAFB6")
    /// Warmer than the interface text, for the one line on an empty chat.
    static let greeting = Pigment("5F5C54", "BDB9AE")
    static let ghost = Pigment("2A2A28", "F1F0EC")
    static let tertiary = Pigment("B3AEA5", "5F5B55")
    struct AccentTrait: UITraitDefinition {
        static let defaultValue = AccentChoice.terracotta.rawValue
        static let affectsColorAppearance = true
    }
    struct Accent {
        let color = UIColor { traits in
            let hex = traits[AccentTrait.self]
            let raw = (AccentChoice(rawValue:hex)?.pigment ?? Pigment(hex)).color.resolvedColor(with:traits)
            // The house colour is one exact value in both appearances.
            if hex == AccentChoice.terracotta.rawValue { return raw }
            // Keep the selected hue, increasing contrast against the canvas.
            let dark = traits.userInterfaceStyle == .dark
            if hex == "FFFFFF" { return dark ? .white : .black }
            var r:CGFloat = 0, g:CGFloat = 0, b:CGFloat = 0, a:CGFloat = 0
            raw.getRed(&r,green:&g,blue:&b,alpha:&a)
            for index in 0...20 {
                let t = CGFloat(index)/20
                let target:CGFloat = dark ? 1 : 0
                let x = r+(target-r)*t, y = g+(target-g)*t, z = b+(target-b)*t
                func linear(_ c:CGFloat) -> CGFloat { c < 0.04045 ? c/12.92 : pow((c+0.055)/1.055,2.4) }
                let light = 0.2126*linear(x)+0.7152*linear(y)+0.0722*linear(z)
                if dark ? light >= 0.24 : light <= 0.18 { return UIColor(red:x,green:y,blue:z,alpha:1) }
            }
            return dark ? .white : .black
        }
    }
    // Message surfaces use a quieter pair than filled controls. Resolve from
    // the window trait so previews, quoted text and the send flight agree.
    static let bubbleFill = messageColor(ink:false)
    static let bubbleInk = messageColor(ink:true)
    private static func messageColor(ink:Bool) -> UIColor {
        UIColor { traits in
            let pair:(Pigment,Pigment)
            switch AccentChoice(rawValue:traits[AccentTrait.self]) ?? .terracotta {
            case .terracotta: pair = (Pigment("FAEEE9","3A221A"),Pigment("93421F","F3BBA6"))
            case .white: pair = (Pigment("EBECEF","252528"),Pigment("17181A","F7F7F8"))
            case .slate: pair = (Pigment("EBEFF5","1C2836"),Pigment("40546C","C0D1E6"))
            case .cobalt: pair = (Pigment("EAF0FF","12254C"),Pigment("204CB4","ADC8FF"))
            case .azure: pair = (Pigment("E7F6FD","00283C"),Pigment("076F9B","92DEFF"))
            case .iris: pair = (Pigment("F2EDFF","30214B"),Pigment("643BAD","D9C1FF"))
            case .berry: pair = (Pigment("FDEDF6","411E32"),Pigment("972868","FFB6DC"))
            case .poppy: pair = (Pigment("FFEDEB","451F21"),Pigment("AE3235","FFAFA9"))
            case .saffron: pair = (Pigment("FFF1DB","392913"),Pigment("874600","FFD28D"))
            case .jade: pair = (Pigment("E2F8EF","07372D"),Pigment("006952","91EDD0"))
            case .lagoon: pair = (Pigment("E0F6F9","00323B"),Pigment("005F72","90E2F2"))
            }
            return (ink ? pair.1 : pair.0).color.resolvedColor(with:traits)
        }
    }
    static let controlAccent = Accent()
    static let onAccent = UIColor { traits in
        traits[AccentTrait.self] == AccentChoice.terracotta.rawValue || traits.userInterfaceStyle != .dark ? .white : .black
    }
    enum AccentChoice:String,CaseIterable {
        // The stored identifiers predate the paired light and dark palette.
        case terracotta = "C6623F", white = "FFFFFF", slate = "526378", cobalt = "3386F5", azure = "2E98FF", iris = "9268EB"
        case berry = "DF568C", poppy = "F36B60", saffron = "ED9B31"
        case jade = "29B582", lagoon = "006E82"

        var name:String {
            switch self {
            case .terracotta: L10n.string("Terracotta", table: .common)
            case .white: L10n.string("White", table: .common)
            case .slate: L10n.string("Slate", table: .common)
            case .cobalt: L10n.string("Cobalt", table: .common)
            case .azure: L10n.string("Azure", table: .common)
            case .iris: L10n.string("Iris", table: .common)
            case .berry: L10n.string("Mulberry", table: .common)
            case .poppy: L10n.string("Poppy", table: .common)
            case .saffron: L10n.string("Saffron", table: .common)
            case .jade: L10n.string("Jade", table: .common)
            case .lagoon: L10n.string("Lagoon", table: .common)
            }
        }

        var pigment:Pigment {
            switch self {
            case .terracotta: Pigment(rawValue)
            case .white: Pigment("FFFFFF")
            case .slate: Pigment("526378","B4C4D7")
            case .cobalt: Pigment("245BE4","85AEFF")
            case .azure: Pigment(rawValue)
            case .iris: Pigment("7044C8","B6A0FF")
            case .berry: Pigment("A53578","F491C6")
            case .poppy: Pigment("C03D36","FF9080")
            case .saffron: Pigment("A35404","FFB750")
            case .jade: Pigment("007657","55D9A5")
            case .lagoon: Pigment("006E82","54CEDF")
            }
        }

        @MainActor var swatch:UIImage {
            let bounds = CGRect(x:1,y:1,width:18,height:18)
            return UIGraphicsImageRenderer(size:CGSize(width:20,height:20)).image { context in
                pigment.color.setFill()
                context.cgContext.fillEllipse(in:bounds)
                UIColor.black.withAlphaComponent(self == .white ? 0.55 : 0.18).setStroke()
                context.cgContext.setLineWidth(1)
                context.cgContext.strokeEllipse(in:bounds.insetBy(dx:0.5,dy:0.5))
            }.withRenderingMode(.alwaysOriginal)
        }
    }
    static var accentChoice:AccentChoice {
        AccentChoice(rawValue:UserDefaults.standard.string(forKey:"theme.accent") ?? "") ?? .terracotta
    }
    static var accentHex:String { accentChoice.rawValue }
    @MainActor static func setAccent(_ choice:AccentChoice) {
        let hex = choice.rawValue
        UserDefaults.standard.set(hex,forKey:"theme.accent")
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            (scene.delegate as? SceneDelegate)?.window?.traitOverrides[AccentTrait.self] = hex
        }
    }
    /// The navigation column sits one quiet step away from the canvas.
    static let column = Pigment("F7F7F7", "101010")
    static let columnLine = Pigment("E6E6E4", "2B2B2B")
    static let glyph = Pigment("575B62", "B0B4BD")
    static let line = Pigment("E4E6EB", "303136")
    static let button = Pigment("FFFFFF", "27282B")
    static let floating = Pigment("F0F1F4","222222")
    static let shadow = Pigment("3A4250")
    static let listening = (Pigment("BFD3EA"), Pigment("9DB9DC"))
    static let speaking = (Pigment("E9A48E"), Pigment("DE8C73"))
    static let idle = (Pigment("E6D7B8"), Pigment("D9C59C"))
    static let margin: CGFloat = 22, promptGap: CGFloat = 22, row: CGFloat = 18
    static let circle: CGFloat = 66, inset: CGFloat = 5, capsuleGap: CGFloat = 22
    static let hit: CGFloat = 44, bar: CGFloat = 48
    static let orbDiameter: CGFloat = 156, composerHeight: CGFloat = 72
    static let messageRadius: CGFloat = 22
    static let sendCapsule = CGSize(width:36,height:36)
    static let composerDisc = CGSize(width:36,height:36)
    static let disc = UIColor { ink.color.resolvedColor(with:$0).withAlphaComponent($0.userInterfaceStyle == .dark ? 0.088 : 0.055) }
    static let inputHeight: CGFloat = 56
    static let compactComposerRadius: CGFloat = 28, expandedComposerRadius: CGFloat = 28
    static let controlTransition: TimeInterval = 0.25, reducedTransition: TimeInterval = 0.14
    static let menuExpand:TimeInterval = 0.40
    static let menuDamping:CGFloat = 0.88
    static let effortRailHeight:CGFloat = 66
    static let mediaWidth:CGFloat = 262
    static let tileHeight:CGFloat = 99
    static let transition = 0.35, tideTransition = 0.6
    static let orbHighlight = Pigment("FFFFFF", "E5EAF0")
    static let navigationBed = UIColor { traits in
        traits.userInterfaceStyle == .dark ? paper.color.resolvedColor(with:traits).withAlphaComponent(0.74) : .clear
    }
    static let shell = UIColor { UIColor.white.withAlphaComponent($0.userInterfaceStyle == .dark ? 0.08 : 0.42) }
    static let stroke = UIColor { UIColor.white.withAlphaComponent($0.userInterfaceStyle == .dark ? 0.16 : 0.70) }

    /// Newsreader for display text and headings. Large settings stay light.
    static func serif(_ size:CGFloat,_ weight:UIFont.Weight,_ style:UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle:style).scaledFont(for:Typeface.heading.font(size,size >= 26 ? .regular : .medium))
    }

    enum TypeRole {
        case title, prompt, user, reply, list, aside, caption, meta
        var size: CGFloat {
            switch self {
            case .title: 22
            case .prompt: 19
            case .user: 23
            case .reply: 22
            case .list: 17
            case .aside: 17
            case .caption: 15
            case .meta: 13.5
            }
        }
        var font: UIFont {
            let weight: UIFont.Weight
            switch self {
            case .title, .prompt, .user: weight = .semibold
            case .list: weight = .medium
            default: weight = .regular
            }
            let base = self == .title ? Typeface.heading.font(size,.medium) : self == .reply ? ReplyType.font(size) : UIFont.face(ofSize: size, weight: weight)
            if self == .meta || self == .caption {
                return UIFontMetrics(forTextStyle: .caption1).scaledFont(for: base)
            }
            let style: UIFont.TextStyle = self == .title ? .title2 : self == .prompt ? .headline : .body
            return UIFontMetrics(forTextStyle:style).scaledFont(for:base)
        }
    }


}

final class TideView: UIView {
    var neutral = false { didSet { setNeedsDisplay() } }
    var browsing = false { didSet { setNeedsDisplay() } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        isUserInteractionEnabled = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
            (view: TideView, _: UITraitCollection) in view.setNeedsDisplay()
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        TideTheme.paper.color.setFill()
        ctx.fill(bounds)
        guard !neutral, traitCollection.userInterfaceStyle != .dark else { return }
        let colors = browsing ? TideTheme.idle : TideTheme.listening
        let fraction: CGFloat = browsing ? 0.20 : (traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0.30 : 0.46)
        let height = bounds.height * fraction
        let alpha: CGFloat = 0.28
        let space = CGColorSpaceCreateDeviceRGB()
        let crest = colors.0.color
        let stops = [crest.withAlphaComponent(0), crest.withAlphaComponent(0.45 * alpha), crest.withAlphaComponent(alpha)]
        if let fill = CGGradient(colorsSpace: space, colors: stops.map(\.cgColor) as CFArray, locations: [0, 0.43, 1]) {
            ctx.drawLinearGradient(fill, start: CGPoint(x: 0, y: bounds.height - height),
                                   end: CGPoint(x: 0, y: bounds.height), options: [])
        }
        let deep = colors.1.color
        if let swell = CGGradient(colorsSpace: space, colors: [deep.withAlphaComponent(0.7 * alpha).cgColor,
                                                               deep.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1]) {
            ctx.translateBy(x: bounds.midX, y: bounds.height * 0.96)
            ctx.scaleBy(x: bounds.width * 0.72, y: height * 0.65)
            ctx.drawRadialGradient(swell, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
        }
    }
}

/// Keep native switch tracking, accessibility and tactile feedback. A white
/// thumb can disappear entirely on a light accent in a dark appearance.
final class AccentSwitch: UISwitch {
    override init(frame: CGRect) {
        super.init(frame: frame)
        onTintColor = TideTheme.controlAccent.color
        syncThumb()
        addAction(UIAction { [weak self] _ in self?.syncThumb() }, for: .valueChanged)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isOn: Bool { didSet { syncThumb() } }
    override func setOn(_ on: Bool, animated: Bool) {
        super.setOn(on, animated: animated)
        syncThumb()
    }
    private func syncThumb() {
        thumbTintColor = isOn ? TideTheme.onAccent : .white
    }
}
