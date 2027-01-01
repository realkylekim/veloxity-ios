import UIKit
import Accelerate

extension Notification.Name {
    static let botProfileDidChange = Notification.Name("si.veloxity.botProfileDidChange")
}

/// Identity is encoded as data by DotContext. Legacy profiles have no creation timestamp.
struct BotProfile: Codable, Equatable {
    enum Character: String, CaseIterable, Codable {
        case cloud = "Bot", sunny = "Sunny", heart = "Lumi", bloom = "Bloom"
        case frog = "Pip", echo = "Echo", muse = "Muse", spark = "Spark"
        case inky = "Inky", mochi = "Mochi", orbit = "Orbit"
        case miso = "Miso", zip = "Zip", sprout = "Sprout"
        var title: String { self == .cloud ? "Dot" : rawValue }
        var tint: Tint {
            switch self {
            case .cloud, .mochi: return .pearl
            case .sunny, .spark, .zip: return .gold
            case .heart, .echo, .orbit: return .rose
            case .bloom, .miso: return .coral
            case .frog, .sprout: return .lime
            case .muse, .inky: return .sky
            }
        }
    }
    enum Tint: String, CaseIterable, Codable {
        case pearl, gold, rose, coral, lime, sky
        func pigment(for character: Character) -> (Int16, Int16, Int16) {
            switch self {
            case .pearl: return (247, 245, 241)
            case .gold: return character == .spark ? (255, 237, 127) : (255, 218, 74)
            case .rose where character == .orbit: return (185, 140, 255)
            case .rose: return character == .echo ? (248, 159, 169) : (232, 101, 232)
            case .coral: return (253, 133, 85)
            case .lime: return (225, 255, 116)
            case .sky where character == .inky: return (83, 209, 237)
            case .sky: return (82, 133, 255)
            }
        }
        var title: String {
            switch self {
            case .pearl: return L10n.string("dots.bot_profile.pearl", table: .dots)
            case .gold: return L10n.string("dots.bot_profile.gold", table: .dots)
            case .rose: return L10n.string("dots.bot_profile.rose", table: .dots)
            case .coral: return L10n.string("dots.bot_profile.coral", table: .dots)
            case .lime: return L10n.string("dots.bot_profile.lime", table: .dots)
            case .sky: return L10n.string("dots.bot_profile.sky", table: .dots)
            }
        }
    }
    var name = Character.cloud.title
    var character = Character.cloud
    var tint: Tint?
    var personality: DotPersonality?
    var dna: [String:Int]?
    var createdAt:Date?
    private static let key = "display.botProfile"
    static var current: Self { read(from: .standard) }
    static func read(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              let profile = try? JSONDecoder().decode(Self.self, from: data), profile.valid else { return Self() }
        if let style = profile.personality,
           !DotPersonality.levels.contains(style.detail) || !DotPersonality.levels.contains(style.expressivity) {
            var recovered = profile
            recovered.personality = nil
            return recovered
        }
        return profile
    }
    var valid: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= 24 && trimmed.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }
    func save(to defaults: UserDefaults = .standard) throws {
        guard valid else { throw CocoaError(.validationMissingMandatoryProperty) }
        var normalized = self
        if let existing = defaults.data(forKey:Self.key) {
            normalized.createdAt = (try? JSONDecoder().decode(Self.self,from:existing))?.createdAt
        } else if normalized.createdAt == nil { normalized.createdAt = Date() }
        normalized.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(try JSONEncoder().encode(normalized), forKey: Self.key)
        if defaults === UserDefaults.standard {
            NotificationCenter.default.post(name: .botProfileDidChange, object: nil)
        }
    }


    private static let portraits: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = MemoryGovernor.shared.recommendedPortraitCacheLimitBytes()
        return cache
    }()

    static func updatePortraitCacheBudget(snapshot: MemorySnapshot? = nil) {
        portraits.totalCostLimit = MemoryGovernor.shared.recommendedPortraitCacheLimitBytes(snapshot: snapshot)
    }

    static func purgePortraitCache() {
        portraits.removeAllObjects()
    }

    /// Orthographic renders of the 3D models. Red stores diffuse lighting and occlusion,
    /// green carries neutral reflections and accessories, blue carries cool bounced light.
    func avatar(size: CGFloat, pose:Int = 0, warmth:Int = 0, sheen:Int = 0) -> UIImage {
        guard size > 0, size.isFinite else { return UIImage() }
        let index = Character.allCases.firstIndex(of: character) ?? 0
        let dye = tint ?? character.tint
        let key = "\(warmth).\(sheen).\(pose).\(index).\(dye.rawValue).\(size)" as NSString
        if let cached = Self.portraits.object(forKey: key) { return cached }
        let scale = UIGraphicsImageRendererFormat.default().scale
        let pixels = max(1, Int((size * scale).rounded()))
        guard let source = UIImage(named: pose == 0 ? "Dot\(index)" : "Glance\(pose)")?.cgImage,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                     bytesPerRow: pixels * 4, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return UIImage() }
        bitmap.interpolationQuality = .high
        bitmap.draw(source, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        let rgb = dye.pigment(for: character)
        // Relight the neutral reflection and bounced light channels independently.
        // The underlying dye and the identity saved to the profile never change.
        let light = Int16(clamping:max(-5,min(5,warmth))) * 12
        let gloss = Int16(clamping:max(-5,min(5,sheen))) * 14
        let matrix: [Int16] = [
            rgb.0, rgb.1, rgb.2, 0,
            255 + gloss, 255 + gloss, 255 + gloss, 0,
            94 + light, 124, 221 - light, 0,
            0, 0, 0, 255
        ]
        var input = vImage_Buffer(data: bitmap.data, height: vImagePixelCount(pixels),
                                  width: vImagePixelCount(pixels), rowBytes: bitmap.bytesPerRow)
        var output = input
        guard vImageMatrixMultiply_ARGB8888(&input, &output, matrix, 255, nil, nil, 0) == kvImageNoError,
              let cgImage = bitmap.makeImage() else { return UIImage() }
        let portrait = UIImage(cgImage: cgImage, scale: CGFloat(pixels) / size, orientation: .up)
        let result = size > 32 ? portrait : UIGraphicsImageRenderer(size:portrait.size).image { renderer in
            renderer.cgContext.setShadow(offset:CGSize(width:0,height:0.7),blur:1.9,color:UIColor.black.withAlphaComponent(0.54).cgColor)
            portrait.draw(at:.zero)
        }
        Self.portraits.setObject(result, forKey: key, cost: pixels * pixels * 4)
        return result
    }
}

/// The whole character tile handles activation. This badge is only a hint.
private final class CharacterEditBadge: UIVisualEffectView {
    init() {
        super.init(effect:nil)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        clipsToBounds = true
        let glyph = UIImageView(image:UIImage(icon:"pencil",withConfiguration:UIImage.SymbolConfiguration(weight:.semibold)))
        glyph.contentMode = .scaleAspectFit
        glyph.tintColor = .white
        glyph.isAccessibilityElement = false
        contentView.install(glyph)
        NSLayoutConstraint.activate([
            glyph.centerXAnchor.constraint(equalTo:contentView.centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo:contentView.centerYAnchor),
            glyph.widthAnchor.constraint(equalTo:contentView.widthAnchor,multiplier:0.54),
            glyph.heightAnchor.constraint(equalTo:glyph.widthAnchor)
        ])
        NotificationCenter.default.addObserver(self,selector:#selector(refresh),name:UIAccessibility.reduceTransparencyStatusDidChangeNotification,object:nil)
        refresh()
    }
    required init?(coder:NSCoder) { fatalError() }

    @objc private func refresh() {
        if UIAccessibility.isReduceTransparencyEnabled {
            effect = nil
            backgroundColor = .darkGray
        } else if #available(iOS 26,*) {
            let material = UIGlassEffect(style:.regular)
            material.tintColor = UIColor(white:0.14,alpha:0.55)
            backgroundColor = .clear
            effect = material
        } else {
            backgroundColor = .clear
            effect = UIBlurEffect(style:.systemChromeMaterialDark)
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.width*0.5
    }
}

final class BotProfileController: UIViewController, UITextFieldDelegate {
    private var draft = BotProfile.current
    private let preview = DotPortrait()
    private let content = UIStackView()
    private let subject = UIStackView()
    private let library = UIStackView()
    private var widthLimit:NSLayoutConstraint!
    private var chrome:DuoHeader!
    private var gridWidth:NSLayoutConstraint!
    private var oneColumn:[NSLayoutConstraint] = []
    private var twoColumns:[NSLayoutConstraint] = []
    private var showingColumns = false
    private let field = UITextField()
    private let namePlate = UIVisualEffectView(effect: glassMaterial(interactive: true))
    private var colorDots: [UIView] = []
    private var colorMarks: [UIImageView] = []
    private var accent:UIColor { TideTheme.controlAccent.color }
    private let scroll = UIScrollView()
    private let swatches = UIStackView()
    private var pigments:[UIButton] = []
    private var wrapped = false
    private func wrapColors(_ wrap:Bool) {
        guard wrap != wrapped else { return }
        wrapped = wrap
        swatches.arrangedSubviews.forEach { $0.removeFromSuperview() }
        swatches.axis = wrap ? .vertical : .horizontal
        if wrap {
            for slice in [pigments.prefix(3),pigments.suffix(3)] {
                let line = UIStackView(arrangedSubviews:Array(slice))
                line.distribution = .fillEqually
                swatches.addArrangedSubview(line)
            }
        } else {
            pigments.forEach(swatches.addArrangedSubview)
        }
    }
    private let hint = label("", .caption, color: TideTheme.reply)
    private let apply = PressFeedbackButton()
    private var tiles: [PressFeedbackButton] = []
    private var artwork: [UIImageView] = []
    private var pencils: [CharacterEditBadge] = []

    init() {
        super.init(nibName: nil, bundle: nil)
        _ = asPage()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TideTheme.paper.color
        let close = GlyphButton("chevron.backward", "Cancel") { [weak self] in self?.finishDetail() }
        close.layer.cornerRadius = 22
        if close.configuration == nil { close.backgroundColor = TideTheme.floating.color }
        var saveStyle = UIButton.Configuration.tideGlass(primary:true)
        saveStyle.cornerStyle = .capsule
        saveStyle.baseForegroundColor = TideTheme.onAccent
        saveStyle.baseBackgroundColor = accent
        saveStyle.contentInsets = .zero
        saveStyle.image = UIImage(icon:"checkmark",withConfiguration:UIImage.SymbolConfiguration(pointSize:19,weight:.semibold))
        apply.configuration = saveStyle
        apply.accessibilityLabel = L10n.string("accessibility.bot_profile.save_character", table: .accessibility)
        apply.addAction(UIAction { [weak self] _ in self?.save() }, for: .touchUpInside)
        view.install(close)
        view.install(apply)
        view.clipsToBounds = true
        let style = PressFeedbackButton(type:.custom)
        style.accessibilityIdentifier = "dot.personality"
        var config = UIButton.Configuration.tideGlass()
        config.image = UIImage(icon:"slider.horizontal.3",withConfiguration:UIImage.SymbolConfiguration(pointSize:16,weight:.medium))
        config.title = L10n.string("dots.dot_personality.personality", table: .dots)
        config.imagePadding = 7
        config.cornerStyle = .capsule
        config.baseForegroundColor = TideTheme.ink.color
        config.titleLineBreakMode = .byTruncatingTail
        style.configuration = config
        style.accessibilityLabel = config.title
        style.accessibilityValue = (draft.personality ?? DotPersonality()).tone.name
        style.addAction(UIAction { [weak self,weak style] _ in
            guard let self,let style else { return }
            self.editPersonality(style)
        },for:.touchUpInside)
        view.install(style)
        chrome = DuoHeader(in:view,lead:close,trail:apply,title:style)
        NSLayoutConstraint.activate([
            style.centerXAnchor.constraint(equalTo:view.safeAreaLayoutGuide.centerXAnchor),
            style.centerYAnchor.constraint(equalTo:chrome.row.centerYAnchor),
            style.heightAnchor.constraint(equalToConstant:TideTheme.hit)
        ])
        view.insertSubview(scroll,belowSubview:close)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.tideEdges(top:[close,style,apply],bottom:[])
        scroll.keyboardDismissMode = .interactive
        scroll.showsVerticalScrollIndicator = false
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        scroll.accessibilityIdentifier = "character.grid"
        scroll.alwaysBounceVertical = true
        if #available(iOS 26, *) {
            scroll.topEdgeEffect.style = .soft
            scroll.bottomEdgeEffect.style = .soft
        }
        [preview,namePlate,hint,swatches].forEach(subject.addArrangedSubview)

        scroll.install(content)
        content.addArrangedSubview(subject)
        content.addArrangedSubview(library)
        library.axis = .vertical
        library.spacing = 16
        let title = label(L10n.string("dots.bot_profile.characters", table: .dots), .list, color: TideTheme.reply)
        title.accessibilityTraits = .header
        library.addArrangedSubview(title)
        library.setCustomSpacing(10, after: title)
        for stack in [subject,content] {
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = 16
        }
        subject.setCustomSpacing(36,after:preview)
        content.spacing = 24
        widthLimit = content.widthAnchor.constraint(lessThanOrEqualToConstant:450)
        oneColumn = [subject.widthAnchor.constraint(equalTo:content.widthAnchor),
                     library.widthAnchor.constraint(equalTo:content.widthAnchor)]
        twoColumns = [subject.widthAnchor.constraint(equalTo:library.widthAnchor)]
        namePlate.contentView.install(field)
        namePlate.clipsToBounds = true
        if namePlate.effect == nil { namePlate.backgroundColor = TideTheme.floating.color }
        if #available(iOS 26, *) {
            namePlate.cornerConfiguration = .capsule()
        } else {
            namePlate.layer.cornerCurve = .continuous
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: BotProfileController, _) in
            controller.refresh(animated: false)
        }
        NSLayoutConstraint.activate(oneColumn)
        let safe = view.safeAreaLayoutGuide
        let width = content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
        gridWidth = width
        width.priority = UILayoutPriority(999)
        preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        preview.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        preview.contentMode = .scaleAspectFit
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            apply.widthAnchor.constraint(equalToConstant: 44), apply.heightAnchor.constraint(equalToConstant: 44),
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            content.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor),
            scroll.contentLayoutGuide.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            width, widthLimit,
            preview.widthAnchor.constraint(equalTo: subject.widthAnchor, multiplier: 0.61),
            preview.heightAnchor.constraint(equalTo: preview.widthAnchor),
            namePlate.widthAnchor.constraint(lessThanOrEqualTo: subject.widthAnchor),
            namePlate.widthAnchor.constraint(greaterThanOrEqualToConstant: 84),
            field.leadingAnchor.constraint(equalTo: namePlate.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: namePlate.trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: namePlate.topAnchor, constant: 4),
            field.bottomAnchor.constraint(equalTo: namePlate.bottomAnchor, constant: -4),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            hint.widthAnchor.constraint(equalTo: subject.widthAnchor),
            swatches.widthAnchor.constraint(equalTo: subject.widthAnchor)
        ])
        field.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .face(ofSize: 31, weight: .semibold))
        field.textColor = TideTheme.reply.color
        field.adjustsFontForContentSizeCategory = true
        field.textAlignment = .center
        field.text = draft.name
        field.accessibilityLabel = L10n.string("accessibility.bot_profile.character_name", table: .accessibility)
        field.delegate = self
        field.returnKeyType = .done
        field.autocorrectionType = .no
        field.addAction(UIAction { [weak self] _ in self?.field.textColor = TideTheme.reply.color }, for: .editingDidEnd)
        field.addAction(UIAction { [weak self] _ in self?.validate() }, for: .editingChanged)
        field.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            field.textColor = TideTheme.ink.color
            scroll.scrollRectToVisible(field.convert(field.bounds.insetBy(dx: 0, dy: -12), to: scroll), animated: true)
        }, for: .editingDidBegin)
        hint.textAlignment = .center
        hint.isHidden = true
        swatches.isHidden = true
        swatches.distribution = .fillEqually
        for tint in BotProfile.Tint.allCases {
            let button = PressFeedbackButton()
            let swatchHeight = button.heightAnchor.constraint(equalToConstant: 44)
            swatchHeight.priority = .defaultHigh
            swatchHeight.isActive = true
            button.accessibilityLabel = tint.title
            let dot = UIView()
            dot.isUserInteractionEnabled = false
            dot.layer.cornerRadius = 15
            dot.layer.borderColor = UIColor.black.withAlphaComponent(0.12).cgColor
            dot.layer.borderWidth = 0.5
            let mark = UIImageView(image: UIImage(icon: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)))
            mark.tintColor = .black
            button.install(dot)
            dot.install(mark)
            colorDots.append(dot)
            colorMarks.append(mark)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 30), dot.heightAnchor.constraint(equalToConstant: 30),
                dot.centerXAnchor.constraint(equalTo: button.centerXAnchor), dot.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                mark.centerXAnchor.constraint(equalTo: dot.centerXAnchor), mark.centerYAnchor.constraint(equalTo: dot.centerYAnchor)
            ])
            button.addAction(UIAction { [weak self] _ in
                self?.draft.tint = tint
                self?.refresh()
            }, for: .touchUpInside)
            pigments.append(button)
            swatches.addArrangedSubview(button)
        }
        let tileCount = 1 + BotProfile.Character.allCases.count
        let columns = 3
        for first in stride(from: 0, to: tileCount, by: columns) {
            let strip = UIStackView()
            strip.distribution = .fillEqually
            strip.spacing = 16
            library.addArrangedSubview(strip)
            for index in first..<(first + columns) {
                guard index < tileCount else { strip.addArrangedSubview(UIView()); continue }
                let tile = PressFeedbackButton()
                tile.heightAnchor.constraint(equalTo: tile.widthAnchor).isActive = true
                tile.layer.cornerRadius = 26
                tile.layer.cornerCurve = .continuous
                tile.backgroundColor = TideTheme.Pigment("ECECF1","414141").color
                tile.tintColor = TideTheme.ink.color
                tile.accessibilityIdentifier = "character.\(index)"
                if index == 0 {
                    tile.accessibilityLabel = L10n.string("accessibility.bot_profile.customize_color", table: .accessibility)
                    tile.setImage(UIImage(icon: "plus",withConfiguration: UIImage.SymbolConfiguration(pointSize: 25, weight: .regular)), for: .normal)
                } else {
                    let character = BotProfile.Character.allCases[index - 1]
                    tile.accessibilityLabel = character.title
                    let image = UIImageView()
                    image.contentMode = .scaleAspectFit
                    image.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                    image.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
                    tile.install(image)
                    artwork.append(image)
                    let pencil = CharacterEditBadge()
                    let badgeWidth = pencil.widthAnchor.constraint(equalTo:tile.widthAnchor,multiplier:0.29)
                    badgeWidth.priority = .init(999)
                    tile.install(pencil)
                    pencils.append(pencil)
                    NSLayoutConstraint.activate([
                        badgeWidth,
                        pencil.heightAnchor.constraint(equalTo:pencil.widthAnchor),
                        pencil.widthAnchor.constraint(greaterThanOrEqualToConstant:16),
                        pencil.widthAnchor.constraint(lessThanOrEqualToConstant:36),
                        pencil.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -8),
                        pencil.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -8),
                        image.widthAnchor.constraint(equalTo: tile.widthAnchor, multiplier: 0.74),
                        image.heightAnchor.constraint(equalTo: image.widthAnchor),
                        image.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
                        image.centerYAnchor.constraint(equalTo: tile.centerYAnchor)
                    ])
                }
                tile.addAction(UIAction { [weak self] _ in self?.select(index) }, for: .touchUpInside)
                strip.addArrangedSubview(tile)
                tiles.append(tile)
            }
        }
        refresh(animated: false)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let usable = view.safeAreaLayoutGuide.layoutFrame
        let space = workspaceSpacing
        chrome.start.constant = space.controls
        chrome.end.constant = -space.controls
        chrome.update(in:self,actions:2)
        let center = (parent as? HomeController)?.duoHeaderCenterY
        chrome.top.constant = center.map { $0 - view.safeAreaInsets.top - TideTheme.hit / 2 } ?? space.top
        gridWidth.constant = -2 * (16 + space.reading)
        let top = view.safeAreaInsets.top + 58 + chrome.top.constant
        if scroll.contentInset.top != top {
            let atTop = scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 1
            scroll.contentInset.top = top
            if atTop { scroll.contentOffset.y = -top }
        }
        scroll.contentInset.bottom = view.safeAreaInsets.bottom + 20
        var gutter:CGFloat = max(24, min(44, usable.width * 0.045))
        if #available(iOS 27.1,*), let fold = view.reservedRegions(kind:.division).first, fold.frame.height > fold.frame.width {
            // The cover's camera and inner display margins are asymmetric.
            gutter = max(gutter,fold.frame.width + abs(usable.midX-fold.frame.midX)*2 + 24)
        }
        // Allow two rows of colour controls in a narrow split detail pane.
        let minimum = 3 * (TideTheme.hit + 20) + 2 * 10
        let wide = usable.width >= 2*minimum + gutter - gridWidth.constant && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let inner = usable.width + gridWidth.constant
        let pane = wide ? (inner-gutter)/2 : inner
        wrapColors(pane < CGFloat(pigments.count) * TideTheme.hit)
        content.spacing = wide ? gutter : 24
        guard wide != showingColumns else { return }
        showingColumns = wide
        NSLayoutConstraint.deactivate(wide ? oneColumn : twoColumns)
        content.alignment = wide ? .top : .center
        content.axis = wide ? .horizontal : .vertical
        widthLimit.constant = wide ? 900 : 450
        NSLayoutConstraint.activate(wide ? twoColumns : oneColumn)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if #unavailable(iOS 26) { namePlate.layer.cornerRadius = namePlate.bounds.height / 2 }
    }

    private func editPersonality(_ button:UIButton) {
        guard children.isEmpty else { return }
        view.endEditing(true)
        let child = DotPersonalityController(profile:draft) { [weak self,weak button] next in
            guard let self,let child = children.first as? DotPersonalityController else { return }
            draft.personality = next
            button?.accessibilityValue = (next ?? DotPersonality()).tone.name
            if child.view.transform == .identity { slide(forward:false) }
            child.willMove(toParent:nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
            UIAccessibility.post(notification:.screenChanged,argument:button)
        }
        addChild(child)
        slide(forward:true)
        view.install(child.view)
        child.view.pinEdges(to:view)
        child.didMove(toParent:self)
        UIAccessibility.post(notification:.screenChanged,argument:nil)
    }
    private func slide(forward:Bool) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let transition = CATransition()
        transition.type = .push
        transition.subtype = forward ? .fromRight : .fromLeft
        transition.duration = 0.28
        transition.timingFunction = CAMediaTimingFunction(controlPoints:0.22,0.74,0.16,1)
        view.layer.add(transition,forKey:"personality")
    }

    private func select(_ index: Int) {
        field.resignFirstResponder()
        if index == 0 || BotProfile.Character.allCases[index-1] == draft.character {
            swatches.isHidden.toggle()
            scroll.setContentOffset(CGPoint(x:0,y:-scroll.adjustedContentInset.top), animated: !UIAccessibility.isReduceMotionEnabled)
        } else {
            let character = BotProfile.Character.allCases[index-1]
            if field.text == draft.character.title {
                field.text = character.title
                validate()
            }
            draft.character = character
            draft.tint = nil
            swatches.isHidden = true
        }
        refresh()
    }

    private func refresh(animated: Bool = true) {
        if animated { TouchFeedback.shared.play(.detent) }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            preview.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
            UIView.animate(withDuration: 0.36, delay: 0, usingSpringWithDamping: 0.76, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) { self.preview.transform = .identity }
        }
        field.placeholder = draft.character.title
        preview.display(draft,size:254)
        for (index,tile) in tiles.enumerated() {
            let selected = index == 0 ? !swatches.isHidden : BotProfile.Character.allCases[index-1] == draft.character
            tile.layer.borderColor = accent.resolvedColor(with: traitCollection).cgColor
            tile.layer.borderWidth = selected && index != 0 ? 3 : 0
            tile.accessibilityTraits = selected ? [.button, .selected] : .button
            if index > 0 {
                let icon = artwork[index-1]
                pencils[index-1].isHidden = !selected
                let base = BotProfile(character: BotProfile.Character.allCases[index-1])
                icon.image = (selected ? draft : base).avatar(size: 104)
                tile.accessibilityHint = selected ? tiles[0].accessibilityLabel : nil
            }
        }
        for (index,button) in pigments.enumerated() {
            let selected = BotProfile.Tint.allCases[index] == (draft.tint ?? draft.character.tint)
            button.accessibilityTraits = selected ? [.button, .selected] : .button
            let rgb = BotProfile.Tint.allCases[index].pigment(for: draft.character)
            colorDots[index].backgroundColor = UIColor(red: CGFloat(rgb.0) / 255, green: CGFloat(rgb.1) / 255,
                                                      blue: CGFloat(rgb.2) / 255, alpha: 1)
            colorMarks[index].isHidden = !selected
            colorDots[index].transform = selected ? CGAffineTransform(scaleX: 1.15, y: 1.15) : .identity
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool { textField.resignFirstResponder() }

    private func validate() {
        field.invalidateIntrinsicContentSize()
        draft.name = field.text ?? ""
        apply.isEnabled = draft.valid
        apply.alpha = draft.valid ? 1 : 0.4
        hint.isHidden = draft.valid
        hint.text = L10n.string("dots.bot_profile.enter_a_name_with_1", table: .dots)
    }
    private func save() {
        view.endEditing(true)
        validate()
        guard draft.valid else { return }
        do {
            try draft.save()
            TouchFeedback.shared.play(.confirm)
            finishDetail()
        } catch {
            hint.text = error.localizedDescription
            hint.isHidden = false
        }
    }
}
